package net.nativemind.flutter_llama

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * FlutterLlamaPlugin — Android JNI bridge for llama.cpp models.
 *
 * Streaming: true one-token-at-a-time via nativeGenerateStreamNext.
 * 33 ms throttle batches rapid tokens to reduce main-thread post overhead.
 */
class FlutterLlamaPlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val TAG = "FlutterLlama"
        private const val CHANNEL_NAME = "flutter_llama"
        private const val EVENT_CHANNEL_NAME = "flutter_llama/stream"

        @Volatile var nativeLibsLoaded = false
            private set
        @Volatile private var loadAttempted = false

        fun ensureLibsLoaded(): Boolean {
            if (loadAttempted) return nativeLibsLoaded
            loadAttempted = true
            return try {
                System.loadLibrary("c++_shared")
                System.loadLibrary("ggml")
                System.loadLibrary("ggml-base")
                System.loadLibrary("ggml-cpu")
                System.loadLibrary("llama")
                System.loadLibrary("flutter_llama_bridge")
                nativeLibsLoaded = true
                Log.d(TAG, "Native libraries loaded")
                true
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to load native libraries: ${e.message}")
                false
            }
        }
    }

    private lateinit var channel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var appContext: Context
    private var eventSink: EventChannel.EventSink? = null
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var modelLoaded = false
    private var modelPath: String? = null
    private var shouldStop = false
    private var pendingStreamArgs: Map<String, Any?>? = null
    @Volatile private var activeStreamSessionId: String? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        channel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL_NAME)
        eventChannel.setStreamHandler(this)

        Log.d(TAG, "Plugin attached to engine")
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getDeviceCapabilities" -> {
                result.success(getDeviceCapabilities())
                return
            }
            "getRuntimeHealth" -> {
                result.success(getRuntimeHealth())
                return
            }
        }
        if (!ensureLibsLoaded()) {
            result.error("NATIVE_UNAVAILABLE", "llama.cpp native libraries failed to load on this device", null)
            return
        }
        when (call.method) {
            "loadModel"      -> loadModel(call, result)
            "generate"       -> generate(call, result)
            "generateStream" -> generateStream(call, result)
            "unloadModel"    -> unloadModel(result)
            "getModelInfo"   -> getModelInfo(result)
            "countTokens" -> result.success(nativeCountTokens(call.argument<String>("prompt") ?: ""))
            "stopGeneration" -> stopGeneration(result)
            "getTokensPerSec" -> result.success(nativeGetTokensPerSec())
            "getAvailableMemory" -> result.success(nativeGetAvailableMemory())
            "clearKvCache" -> {
                nativeClearKvCache()
                result.success(null)
            }
            "getContextFill" -> result.success(nativeGetContextFill().toDouble())
            "getKvBytesPerToken" -> {
                val keyType = call.argument<Int>("keyType") ?: 1
                val valType = call.argument<Int>("valType") ?: 1
                result.success(nativeGetKvBytesPerToken(keyType, valType))
            }
            else             -> result.notImplemented()
        }
    }

    private fun getDeviceCapabilities(): HashMap<String, Any> {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        return hashMapOf(
            "totalRamBytes" to info.totalMem,
            "cpuCount" to Runtime.getRuntime().availableProcessors()
        )
    }

    private fun getRuntimeHealth(): HashMap<String, Any> {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = ActivityManager.MemoryInfo()
        am.getMemoryInfo(info)
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
        val thermalStatus = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            pm.currentThermalStatus
        } else {
            0
        }
        return hashMapOf(
            "platform" to "android",
            "totalRamBytes" to info.totalMem,
            "availableMemoryBytes" to info.availMem,
            "cpuCount" to Runtime.getRuntime().availableProcessors(),
            "lowMemory" to info.lowMemory,
            "lowPowerMode" to pm.isPowerSaveMode,
            "thermalState" to thermalStatus,
            // This build explicitly disables GGML_VULKAN/GGML_OPENCL.
            "androidGpuSupported" to false
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        executor.shutdown()
    }

    // -------------------------------------------------------------------------
    // EventChannel.StreamHandler
    // -------------------------------------------------------------------------

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        val args = pendingStreamArgs
        if (events != null && args != null) {
            pendingStreamArgs = null
            startStreamGeneration(args, events)
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        shouldStop = true
        activeStreamSessionId = null
    }

    // -------------------------------------------------------------------------
    // loadModel
    // -------------------------------------------------------------------------

    private fun loadModel(call: MethodCall, result: Result) {
        executor.execute {
            try {
                val path = call.argument<String>("modelPath")
                if (path == null) {
                    mainHandler.post { result.error("INVALID_ARGS", "Missing modelPath", null) }
                    return@execute
                }

                val nThreads       = call.argument<Int>("nThreads")            ?: 4
                val nGpuLayers     = call.argument<Int>("nGpuLayers")          ?: 0
                val contextSize    = call.argument<Int>("contextSize")          ?: 2048
                val batchSize      = call.argument<Int>("batchSize")            ?: 512
                val physicalBatch  = call.argument<Int>("physicalBatchSize")    ?: 0
                val useGpu         = call.argument<Boolean>("useGpu")           ?: true
                val verbose        = call.argument<Boolean>("verbose")          ?: false
                val flashAttn      = call.argument<Boolean>("flashAttention")   ?: false
                val keyCacheType   = call.argument<Int>("keyCacheType")         ?: 1  // GGML_TYPE_F16
                val valueCacheType = call.argument<Int>("valueCacheType")       ?: 1
                val useMlock       = call.argument<Boolean>("useMemoryLock")    ?: false
                val useMmap        = call.argument<Boolean>("useMemoryMapping") ?: true

                if (!File(path).exists()) {
                    mainHandler.post {
                        result.error("MODEL_NOT_FOUND", "Model file not found: $path", null)
                    }
                    return@execute
                }

                modelPath = path
                val success = nativeInitModel(
                    path, nThreads, nGpuLayers, contextSize, batchSize,
                    physicalBatch, useGpu, verbose,
                    flashAttn, keyCacheType, valueCacheType, useMlock, useMmap
                )
                modelLoaded = success

                mainHandler.post {
                    if (success) {
                        Log.d(TAG, "Model loaded: $path")
                        result.success(true)
                    } else {
                        result.error("INIT_FAILED", "Failed to initialize model", null)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error loading model", e)
                mainHandler.post { result.error("EXCEPTION", e.message, null) }
            }
        }
    }

    // -------------------------------------------------------------------------
    // generate (blocking)
    // -------------------------------------------------------------------------

    private fun generate(call: MethodCall, result: Result) {
        if (!modelLoaded) { result.error("MODEL_NOT_LOADED", "Model not loaded", null); return }

        executor.execute {
            try {
                val prompt = call.argument<String>("prompt")
                if (prompt == null) {
                    mainHandler.post { result.error("INVALID_ARGS", "Missing prompt", null) }
                    return@execute
                }

                val temperature   = call.argument<Double>("temperature")?.toFloat()  ?: 0.8f
                val topP          = call.argument<Double>("topP")?.toFloat()          ?: 0.95f
                val topK          = call.argument<Int>("topK")                         ?: 40
                val maxTokens     = call.argument<Int>("maxTokens")                    ?: 512
                val repeatPenalty = call.argument<Double>("repeatPenalty")?.toFloat() ?: 1.1f
                val minP          = call.argument<Double>("minP")?.toFloat()           ?: 0.05f
                val useMirostat   = call.argument<Boolean>("useMirostat")              ?: false
                val mirostatTau   = call.argument<Double>("mirostatTau")?.toFloat()   ?: 5.0f
                val mirostatEta   = call.argument<Double>("mirostatEta")?.toFloat()   ?: 0.1f
                val useDynatemp   = call.argument<Boolean>("useDynatemp")             ?: false
                val dynatempRange = call.argument<Double>("dynatempRange")?.toFloat() ?: 0.5f

                shouldStop = false
                val startTime = System.currentTimeMillis()

                val genResult = nativeGenerate(
                    prompt, temperature, topP, topK, maxTokens,
                    repeatPenalty, minP,
                    useMirostat, mirostatTau, mirostatEta,
                    useDynatemp, dynatempRange
                )

                val elapsed = System.currentTimeMillis() - startTime

                mainHandler.post {
                    if (genResult != null) {
                        result.success(hashMapOf(
                            "text" to genResult.text,
                            "tokensGenerated" to genResult.tokensGenerated,
                            "generationTimeMs" to elapsed
                        ))
                        Log.d(TAG, "Generated ${genResult.tokensGenerated} tokens in ${elapsed}ms")
                    } else {
                        result.error("GENERATION_FAILED", "Generation returned null", null)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error generating", e)
                mainHandler.post { result.error("EXCEPTION", e.message, null) }
            }
        }
    }

    // -------------------------------------------------------------------------
    // generateStream — true streaming with 33 ms throttle
    // -------------------------------------------------------------------------

    private fun generateStream(call: MethodCall, result: Result) {
        if (!modelLoaded) { result.error("MODEL_NOT_LOADED", "Model not loaded", null); return }

        val args = (call.arguments as? Map<*, *>)?.mapKeys { it.key.toString() }
        if (args == null || args["prompt"] !is String) {
            result.error("INVALID_ARGS", "Missing prompt", null)
            return
        }

        shouldStop = true
        pendingStreamArgs = args
        activeStreamSessionId = args["sessionId"] as? String
        result.success(null)

        val sink = eventSink
        if (sink != null) {
            pendingStreamArgs = null
            startStreamGeneration(args, sink)
        }
    }

    private fun startStreamGeneration(args: Map<String, Any?>, sink: EventChannel.EventSink) {
        executor.execute {
            try {
                val sessionId = args["sessionId"] as? String
                val prompt = args["prompt"] as String
                val temperature   = (args["temperature"] as? Double)?.toFloat() ?: 0.8f
                val topP          = (args["topP"] as? Double)?.toFloat() ?: 0.95f
                val topK          = args["topK"] as? Int ?: 40
                val maxTokens     = args["maxTokens"] as? Int ?: 512
                val repeatPenalty = (args["repeatPenalty"] as? Double)?.toFloat() ?: 1.1f
                val minP          = (args["minP"] as? Double)?.toFloat() ?: 0.05f
                val useMirostat   = args["useMirostat"] as? Boolean ?: false
                val mirostatTau   = (args["mirostatTau"] as? Double)?.toFloat() ?: 5.0f
                val mirostatEta   = (args["mirostatEta"] as? Double)?.toFloat() ?: 0.1f
                val useDynatemp   = args["useDynatemp"] as? Boolean ?: false
                val dynatempRange = (args["dynatempRange"] as? Double)?.toFloat() ?: 0.5f

                shouldStop = false

                val initOk = nativeGenerateStreamInit(
                    prompt, temperature, topP, topK, maxTokens,
                    repeatPenalty, minP,
                    useMirostat, mirostatTau, mirostatEta,
                    useDynatemp, dynatempRange
                )
                if (!initOk) {
                    val stopReason = nativeGetLastStopReason()
                    val code = if (stopReason == 1) "MEMORY_PRESSURE" else "GENERATION_FAILED"
                    val message = if (stopReason == 1) {
                        "Generation stopped to avoid running out of memory."
                    } else {
                        "Generation failed while preparing the prompt."
                    }
                    postIfActive(sessionId, sink) {
                        sink.error(
                            code,
                            message,
                            null
                        )
                    }
                    return@execute
                }

                // 33 ms streaming throttle
                var lastEmitTime = System.currentTimeMillis()
                val pendingBuffer = StringBuilder()

                while (!shouldStop) {
                    val token = nativeGenerateStreamNext()
                    if (token == null) {
                        // Flush any buffered text before ending
                        if (pendingBuffer.isNotEmpty()) {
                            val flushed = pendingBuffer.toString()
                            pendingBuffer.clear()
                            postIfActive(sessionId, sink) { sink.success(flushed) }
                        }
                        break
                    }

                    pendingBuffer.append(token)
                    val now = System.currentTimeMillis()
                    if (now - lastEmitTime >= 33L) {
                        val batch = pendingBuffer.toString()
                        pendingBuffer.clear()
                        lastEmitTime = now
                        postIfActive(sessionId, sink) { sink.success(batch) }
                    }
                }

                val stopReason = nativeGetLastStopReason()
                nativeGenerateStreamEnd()

                if (stopReason == 1) {
                    postIfActive(sessionId, sink) { sink.error(
                            "MEMORY_PRESSURE",
                            "Generation stopped to avoid running out of memory.",
                            null
                        ) }
                } else {
                    postIfActive(sessionId, sink) { sink.endOfStream() }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error in streaming generation", e)
                val sessionId = args["sessionId"] as? String
                postIfActive(sessionId, sink) {
                    sink.error("EXCEPTION", e.message, null)
                }
            }
        }
    }

    private fun postIfActive(
        sessionId: String?,
        sink: EventChannel.EventSink,
        action: () -> Unit
    ) {
        mainHandler.post {
            if (sessionId == null || activeStreamSessionId == sessionId) {
                action()
            }
        }
    }

    // -------------------------------------------------------------------------
    // unloadModel / getModelInfo / stopGeneration
    // -------------------------------------------------------------------------

    private fun unloadModel(result: Result) {
        if (modelLoaded) {
            nativeFreeModel()
            modelLoaded = false
            modelPath = null
            Log.d(TAG, "Model unloaded")
        }
        result.success(null)
    }

    private fun getModelInfo(result: Result) {
        if (!modelLoaded || modelPath == null) { result.success(null); return }
        try {
            val info = nativeGetModelInfo()
            if (info != null) {
                result.success(hashMapOf(
                    "modelPath"   to modelPath!!,
                    "nParams"     to info.nParams,
                    "nLayers"     to info.nLayers,
                    "contextSize" to info.contextSize
                ))
            } else {
                result.success(null)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error getting model info", e)
            result.success(null)
        }
    }

    private fun stopGeneration(result: Result) {
        shouldStop = true
        nativeStopGeneration()
        result.success(null)
    }

    // -------------------------------------------------------------------------
    // JNI declarations
    // -------------------------------------------------------------------------

    private external fun nativeInitModel(
        modelPath: String,
        nThreads: Int,
        nGpuLayers: Int,
        contextSize: Int,
        batchSize: Int,
        physicalBatchSize: Int,
        useGpu: Boolean,
        verbose: Boolean,
        flashAttn: Boolean,
        keyCacheType: Int,
        valueCacheType: Int,
        useMlock: Boolean,
        useMmap: Boolean
    ): Boolean

    private external fun nativeGenerate(
        prompt: String,
        temperature: Float,
        topP: Float,
        topK: Int,
        maxTokens: Int,
        repeatPenalty: Float,
        minP: Float,
        useMirostat: Boolean,
        mirostatTau: Float,
        mirostatEta: Float,
        useDynatemp: Boolean,
        dynatempRange: Float
    ): GenerationResult?

    private external fun nativeGenerateStreamInit(
        prompt: String,
        temperature: Float,
        topP: Float,
        topK: Int,
        maxTokens: Int,
        repeatPenalty: Float,
        minP: Float,
        useMirostat: Boolean,
        mirostatTau: Float,
        mirostatEta: Float,
        useDynatemp: Boolean,
        dynatempRange: Float
    ): Boolean

    private external fun nativeGenerateStreamNext(): String?

    private external fun nativeGenerateStreamEnd()

    private external fun nativeGetLastStopReason(): Int

    private external fun nativeGetModelInfo(): ModelInfo?

    private external fun nativeCountTokens(prompt: String): Int

    private external fun nativeFreeModel()

    private external fun nativeStopGeneration()

    private external fun nativeGetTokensPerSec(): Double

    private external fun nativeGetAvailableMemory(): Long

    private external fun nativeClearKvCache()

    private external fun nativeGetContextFill(): Float

    private external fun nativeGetKvBytesPerToken(keyType: Int, valueType: Int): Long

    // -------------------------------------------------------------------------
    // Data classes (JNI result types)
    // -------------------------------------------------------------------------

    data class GenerationResult(
        val text: String,
        val tokensGenerated: Int
    )

    data class ModelInfo(
        val nParams: Long,
        val nLayers: Int,
        val contextSize: Int
    )
}
