package net.nativemind.flutter_llama

import android.os.Handler
import android.os.Looper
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
    private var eventSink: EventChannel.EventSink? = null
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var modelLoaded = false
    private var modelPath: String? = null
    private var shouldStop = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        channel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL_NAME)
        eventChannel.setStreamHandler(this)

        Log.d(TAG, "Plugin attached to engine")
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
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
            "stopGeneration" -> stopGeneration(result)
            "getTokensPerSec" -> result.success(nativeGetTokensPerSec())
            else             -> result.notImplemented()
        }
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
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        shouldStop = true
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

        val sink = eventSink
        if (sink == null) { result.error("NO_EVENT_SINK", "Event channel not initialized", null); return }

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

                nativeGenerateStreamInit(
                    prompt, temperature, topP, topK, maxTokens,
                    repeatPenalty, minP,
                    useMirostat, mirostatTau, mirostatEta,
                    useDynatemp, dynatempRange
                )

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
                            mainHandler.post { sink.success(flushed) }
                        }
                        break
                    }

                    pendingBuffer.append(token)
                    val now = System.currentTimeMillis()
                    if (now - lastEmitTime >= 33L) {
                        val batch = pendingBuffer.toString()
                        pendingBuffer.clear()
                        lastEmitTime = now
                        mainHandler.post { sink.success(batch) }
                    }
                }

                nativeGenerateStreamEnd()

                mainHandler.post {
                    sink.endOfStream()
                    result.success(null)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error in streaming generation", e)
                mainHandler.post {
                    sink.error("EXCEPTION", e.message, null)
                    result.error("EXCEPTION", e.message, null)
                }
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
    )

    private external fun nativeGenerateStreamNext(): String?

    private external fun nativeGenerateStreamEnd()

    private external fun nativeGetModelInfo(): ModelInfo?

    private external fun nativeFreeModel()

    private external fun nativeStopGeneration()

    private external fun nativeGetTokensPerSec(): Double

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
