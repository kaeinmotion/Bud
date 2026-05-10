import Flutter
import UIKit
import Foundation
import PDFKit
import Vision
import AVFoundation

/**
 * FlutterLlamaPlugin - плагин для работы с llama.cpp моделями на iOS
 * 
 * Поддерживает:
 * - Загрузку GGUF моделей
 * - GPU ускорение через Metal
 * - Потоковую и обычную генерацию
 */
@available(iOS 13.0, *)
public class FlutterLlamaPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private var modelLoaded = false
    private var modelPath: String?
    let queue = DispatchQueue(label: "net.nativemind.flutter_llama", qos: .userInitiated)
    private var eventSink: FlutterEventSink?
    private var shouldStop = false
    private var memoryWarningObserver: NSObjectProtocol?
    private var loadedNThreads: Int32 = 4

    // Background task assertion — prevents iOS from suspending the process
    // mid-generation when the user switches apps. iOS grants ~30 extra seconds;
    // we end it as soon as generation completes or is stopped.
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid

    // Stored when generateStream fires before Dart subscribes to EventChannel.
    // Generation starts in onListen once the event sink is available.
    private var pendingStreamArgs: [String: Any]?
    private var activeStreamSessionId: String?

    // MARK: - Core ML backend
    let coreML = CoreMLLLM()
    private var coreMLSink: FlutterEventSink?
    private var coreMLEventChannel: FlutterEventChannel?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "flutter_llama",
            binaryMessenger: registrar.messenger()
        )

        let eventChannel = FlutterEventChannel(
            name: "flutter_llama/stream",
            binaryMessenger: registrar.messenger()
        )

        let instance = FlutterLlamaPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
        eventChannel.setStreamHandler(instance)

        // CoreML uses a separate event channel so it never interferes with llama.cpp streams.
        let coreMLChannel = FlutterEventChannel(
            name: "flutter_llama/coreml_stream",
            binaryMessenger: registrar.messenger()
        )
        instance.coreMLEventChannel = coreMLChannel
        coreMLChannel.setStreamHandler(instance.coreMLStreamHandler)

        instance.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak instance] _ in
            guard let instance else { return }
            // Stop generation immediately.
            instance.shouldStop = true
            llama_stop_generation()
            // If critically low, clear KV cache to reclaim ~50% of KV memory.
            // If under 40 MB, unload the model entirely to avoid jetsam termination.
            let avail = llama_get_available_memory()
            if avail < 40_000_000 {
                NSLog("[FlutterLlama] Memory warning: %llu bytes available — unloading model", avail)
                llama_cpp_bridge_free_model()
                instance.modelLoaded = false
            } else {
                NSLog("[FlutterLlama] Memory warning: %llu bytes available — clearing KV cache", avail)
                llama_clear_kv_cache()
            }
        }

        NSLog("[FlutterLlama] Plugin registered")
    }

    deinit {
        if let obs = memoryWarningObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // Lazily-created CoreML stream handler so self doesn't have to conform to two protocols.
    private lazy var coreMLStreamHandler: _CoreMLStreamHandler = _CoreMLStreamHandler(plugin: self)

    // MARK: - Audio Classifier
    lazy var classifier = CoreMLClassifier()
    private var audioEngine: AVAudioEngine?
    private var recordedSamples: [Float] = []
    private var isRecording = false

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "loadModel":
            loadModel(call: call, result: result)
        case "generate":
            generate(call: call, result: result)
        case "generateStream":
            generateStream(call: call, result: result)
        case "unloadModel":
            unloadModel(result: result)
        case "getModelInfo":
            getModelInfo(result: result)
        case "countTokens":
            let args = call.arguments as? [String: Any]
            let prompt = args?["prompt"] as? String ?? ""
            let count = prompt.withCString { cPrompt in
                llama_count_tokens(cPrompt)
            }
            result(Int(count))
        case "stopGeneration":
            stopGeneration(result: result)
        case "getDeviceCapabilities":
            getDeviceCapabilities(result: result)
        case "getRuntimeHealth":
            getRuntimeHealth(result: result)
        case "getKvBytesPerToken":
            let args = call.arguments as? [String: Any]
            let keyType = Int32((args?["keyType"] as? Int) ?? 1)
            let valType = Int32((args?["valType"] as? Int) ?? 1)
            result(Int(llama_get_kv_bytes_per_token(keyType, valType)))
        case "clearKvCache":
            llama_clear_kv_cache()
            result(nil)
        case "getContextFill":
            result(Double(llama_get_context_fill_pct()))
        case "getTokensPerSec":
            result(llama_get_tokens_per_sec())
        case "getMemoryFootprint":
            result(Int(llama_get_memory_footprint()))
        case "getJetsamLimit":
            result(Int(llama_get_jetsam_limit()))
        case "getAvailableMemory":
            result(Int(llama_get_available_memory()))
        case "setNThreadsHint":
            let n = Int32((call.arguments as? [String: Any])?["nThreads"] as? Int ?? 4)
            llama_set_n_threads_hint(n)
            result(nil)
        case "ocrImage":
            ocrImage(call: call, result: result)
        case "extractPdfText":
            extractPdfText(call: call, result: result)
        // Core ML methods
        case "loadCoreMLModel":
            loadCoreMLModel(call: call, result: result)
        case "unloadCoreMLModel":
            coreML.unload()
            result(nil)
        case "stopCoreMLGeneration":
            coreML.shouldStop = true
            result(nil)
        case "generateCoreMLStream":
            generateCoreMLStream(call: call, result: result)
        case "coreMLHasTokenizer":
            result(coreML.tokenizer != nil)

        // MARK: Classifier cases
        case "loadClassifier":
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "path required", details: nil))
                return
            }
            // MLModel(contentsOf:) is synchronous and compiles the model on first run —
            // dispatch to background to avoid blocking the main thread (watchdog kill).
            queue.async { [weak self] in
                guard let self else { return }
                let err = self.classifier.load(modelPath: path)
                DispatchQueue.main.async { result(err) }
            }

        case "unloadClassifier":
            classifier.unload()
            result(nil)

        case "classifierLabels":
            result(classifier.classLabels)

        case "startRecording":
            startAudioRecording(result: result)

        case "stopAndClassify":
            let topK = (call.arguments as? [String: Any])?["topK"] as? Int ?? 5
            stopAndClassify(topK: topK, result: result)

        case "classifyFile":
            guard let args = call.arguments as? [String: Any],
                  let path = args["path"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "path required", details: nil))
                return
            }
            let topK = args["topK"] as? Int ?? 5
            classifyFile(path: path, topK: topK, result: result)

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - Core ML loading

    private func loadCoreMLModel(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let path = args["modelPath"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "modelPath required", details: nil))
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            if let err = self.coreML.load(modelPath: path) {
                DispatchQueue.main.async {
                    result(FlutterError(code: "COREML_LOAD_FAILED", message: err, details: nil))
                }
            } else {
                DispatchQueue.main.async {
                    result(["hasTokenizer": self.coreML.tokenizer != nil])
                }
            }
        }
    }

    // MARK: - Core ML streaming

    private func generateCoreMLStream(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any] else {
            result(FlutterError(code: "INVALID_ARGS", message: "args required", details: nil))
            return
        }
        coreMLStreamHandler.pendingArgs = args
        coreML.shouldStop = true   // cancel any in-progress CoreML generation
        result(nil)
    }

    // MARK: - FlutterStreamHandler (llama.cpp stream)

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        // If generateStream fired before Dart subscribed, start generation now.
        if let args = pendingStreamArgs {
            pendingStreamArgs = nil
            _startStreamGeneration(args: args, eventSink: events)
        }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        shouldStop = true
        activeStreamSessionId = nil
        return nil
    }

    private func dispatchStreamEventIfActive(_ sessionId: String?, _ send: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if sessionId == nil || self.activeStreamSessionId == sessionId {
                send()
            }
        }
    }
    
    // MARK: - Load Model
    
    private func loadModel(call: FlutterMethodCall, result: @escaping FlutterResult) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let args = call.arguments as? [String: Any],
                  let modelPath = args["modelPath"] as? String else {
                DispatchQueue.main.async {
                    result(FlutterError(
                        code: "INVALID_ARGS",
                        message: "Missing required arguments",
                        details: nil
                    ))
                }
                return
            }
            
            let nThreads = args["nThreads"] as? Int ?? 4
            self.loadedNThreads = Int32(nThreads)
            let nGpuLayers = args["nGpuLayers"] as? Int ?? 0
            let contextSize = args["contextSize"] as? Int ?? 2048
            let batchSize = args["batchSize"] as? Int ?? 512
            let physicalBatchSize = args["physicalBatchSize"] as? Int ?? 512
            let useGpu = args["useGpu"] as? Bool ?? true
            let verbose = args["verbose"] as? Bool ?? false
            let flashAttention = args["flashAttention"] as? Bool ?? false
            let keyCacheType = args["keyCacheType"] as? Int ?? 1
            let valueCacheType = args["valueCacheType"] as? Int ?? 1
            let useMemoryLock = args["useMemoryLock"] as? Bool ?? false
            let useMemoryMapping = args["useMemoryMapping"] as? Bool ?? true
            
            // Check if model file exists
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: modelPath) else {
                DispatchQueue.main.async {
                    result(FlutterError(
                        code: "MODEL_NOT_FOUND",
                        message: "Model file not found: \(modelPath)",
                        details: nil
                    ))
                }
                return
            }
            
            self.modelPath = modelPath

            // Initialize model through llama.cpp C++ bridge
            // modelPath.withCString keeps the C string alive for the duration of the call.
            let success = modelPath.withCString { cPath in
                llama_init_model(
                    cPath,
                    Int32(nThreads),
                    Int32(nGpuLayers),
                    Int32(contextSize),
                    Int32(batchSize),
                    Int32(physicalBatchSize),
                    useGpu,
                    verbose,
                    flashAttention,
                    Int32(keyCacheType),
                    Int32(valueCacheType),
                    useMemoryLock,
                    useMemoryMapping
                )
            }
            
            self.modelLoaded = success
            
            DispatchQueue.main.async {
                if success {
                    NSLog("[FlutterLlama] Model loaded: \(modelPath)")
                    NSLog("[FlutterLlama] GPU layers: \(nGpuLayers), threads: \(nThreads), context: \(contextSize)")
                    result(true)
                } else {
                    result(FlutterError(
                        code: "INIT_FAILED",
                        message: "Failed to initialize model",
                        details: nil
                    ))
                }
            }
        }
    }
    
    // MARK: - Generate (blocking)
    
    private func generate(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard modelLoaded else {
            result(FlutterError(
                code: "MODEL_NOT_LOADED",
                message: "Model not loaded",
                details: nil
            ))
            return
        }
        
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let args = call.arguments as? [String: Any],
                  let prompt = args["prompt"] as? String else {
                DispatchQueue.main.async {
                    result(FlutterError(
                        code: "INVALID_ARGS",
                        message: "Missing prompt",
                        details: nil
                    ))
                }
                return
            }
            
            let temperature = (args["temperature"] as? Double) ?? 0.8
            let topP = (args["topP"] as? Double) ?? 0.95
            let topK = (args["topK"] as? Int) ?? 40
            let maxTokens = (args["maxTokens"] as? Int) ?? 512
            let repeatPenalty = (args["repeatPenalty"] as? Double) ?? 1.1
            
            self.shouldStop = false
            let startTime = Date()
            
            // Generate through llama.cpp C++ bridge
            var outputBuffer = [CChar](repeating: 0, count: 16384)
            var tokensGenerated: Int32 = 0
            
            let success = prompt.withCString { cPrompt in
                llama_generate(
                    cPrompt,
                    Float(temperature),
                    Float(topP),
                    Int32(topK),
                    Int32(maxTokens),
                    Float(repeatPenalty),
                    &outputBuffer,
                    Int32(outputBuffer.count),
                    &tokensGenerated
                )
            }
            
            let generationTime = Int(Date().timeIntervalSince(startTime) * 1000)
            
            DispatchQueue.main.async {
                if success {
                    let responseText = String(cString: outputBuffer)
                    let response: [String: Any] = [
                        "text": responseText,
                        "tokensGenerated": Int(tokensGenerated),
                        "generationTimeMs": generationTime
                    ]
                    NSLog("[FlutterLlama] Generated: \(tokensGenerated) tokens in \(generationTime)ms")
                    result(response)
                } else {
                    result(FlutterError(
                        code: "GENERATION_FAILED",
                        message: "Failed to generate response",
                        details: nil
                    ))
                }
            }
        }
    }
    
    // MARK: - Generate Stream

    // Stores args and calls result(nil) immediately so Dart's awaiting invokeMethod
    // unblocks and proceeds to subscribe to EventChannel (firing onListen → generation starts).
    private func generateStream(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard modelLoaded else {
            result(FlutterError(code: "MODEL_NOT_LOADED", message: "Model not loaded", details: nil))
            return
        }

        guard let args = call.arguments as? [String: Any],
              let _ = args["prompt"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Missing prompt", details: nil))
            return
        }

        shouldStop = true          // cancel any in-progress generation
        pendingStreamArgs = args   // generation starts in onListen
        activeStreamSessionId = args["sessionId"] as? String
        result(nil)                // unblock Dart immediately
    }

    private func _startStreamGeneration(args: [String: Any], eventSink: @escaping FlutterEventSink) {
        queue.async { [weak self] in
            guard let self = self else { return }

            let prompt         = args["prompt"] as! String
            let temperature    = Float((args["temperature"]    as? Double) ?? 0.8)
            let topP           = Float((args["topP"]           as? Double) ?? 0.95)
            let topK           = Int32((args["topK"]           as? Int)    ?? 40)
            let maxTokens      = Int32((args["maxTokens"]      as? Int)    ?? 512)
            let repeatPenalty  = Float((args["repeatPenalty"]  as? Double) ?? 1.1)
            let minP           = Float((args["minP"]           as? Double) ?? 0.05)
            let useMirostat    = (args["useMirostat"]    as? Bool)   ?? false
            let mirostatTau    = Float((args["mirostatTau"]    as? Double) ?? 5.0)
            let mirostatEta    = Float((args["mirostatEta"]    as? Double) ?? 0.1)
            let useDynatemp    = (args["useDynatemp"]    as? Bool)   ?? false
            let dynatempRange  = Float((args["dynatempRange"]  as? Double) ?? 0.5)
            let sessionId      = args["sessionId"] as? String

            self.shouldStop = false

            // Acquire background task — iOS suspending the app mid-generation
            // (user switches away) would corrupt the KV cache state and crash
            // on resume. The background task buys ~30 s to finish gracefully.
            self.bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "llama_stream") {
                // Expiry handler: iOS is about to suspend — stop cleanly.
                self.shouldStop = true
                llama_stop_generation()
                UIApplication.shared.endBackgroundTask(self.bgTaskID)
                self.bgTaskID = .invalid
            }

            let initOk = prompt.withCString { cPrompt in
                llama_generate_stream_init(
                    cPrompt, temperature, topP, topK, maxTokens, repeatPenalty, minP,
                    useMirostat, mirostatTau, mirostatEta, useDynatemp, dynatempRange
                )
            }

            guard initOk else {
                UIApplication.shared.endBackgroundTask(self.bgTaskID)
                self.bgTaskID = .invalid
                let stopReason = llama_get_last_stop_reason()
                let code = stopReason == 1 ? "MEMORY_PRESSURE" : "GENERATION_FAILED"
                let message = stopReason == 1
                    ? "Generation stopped to avoid running out of memory."
                    : "Generation failed while preparing the prompt."
                self.dispatchStreamEventIfActive(sessionId) {
                    eventSink(FlutterError(
                        code: code,
                        message: message,
                        details: nil
                    ))
                }
                return
            }

            var tokenBuffer = [CChar](repeating: 0, count: 256)
            var batch = ""
            var lastFlush = DispatchTime.now()
            var completedNaturally = false
            var tokenCount = 0
            var thermalStop = false

            var throttled = false
            while !self.shouldStop {
                let hasMore = llama_generate_stream_next(&tokenBuffer, Int32(tokenBuffer.count))
                tokenCount += 1
                // Thermal check every 20 tokens.
                // .serious: reduce threads 50% to slow heat generation (don't stop).
                // .critical: stop immediately before iOS kills the process.
                if tokenCount % 20 == 0 {
                    switch ProcessInfo.processInfo.thermalState {
                    case .critical:
                        thermalStop = true
                        self.shouldStop = true
                        llama_stop_generation()
                    case .serious where !throttled:
                        llama_set_n_threads_hint(max(1, self.loadedNThreads / 2))
                        throttled = true
                    default:
                        if throttled {
                            llama_set_n_threads_hint(self.loadedNThreads)
                            throttled = false
                        }
                    }
                }
                if hasMore {
                    batch += String(cString: tokenBuffer)
                    let now = DispatchTime.now()
                    let elapsedMs = Double(now.uptimeNanoseconds - lastFlush.uptimeNanoseconds) / 1_000_000
                    // Flush every 4 tokens or every 50ms — whichever comes first.
                    if batch.count >= 4 || elapsedMs >= 50 {
                        let toSend = batch
                        batch = ""
                        lastFlush = now
                        self.dispatchStreamEventIfActive(sessionId) { eventSink(toSend) }
                    }
                } else {
                    completedNaturally = llama_get_last_stop_reason() == 0
                    break
                }
            }

            // Only flush and send EOF when generation completed naturally.
            // When stopped externally, Dart already cancelled its subscription —
            // sending FlutterEndOfEventStream here would be delivered to the NEXT
            // subscription on the same EventChannel name, closing the new stream.
            if completedNaturally {
                if !batch.isEmpty {
                    let toSend = batch
                    self.dispatchStreamEventIfActive(sessionId) { eventSink(toSend) }
                }
                llama_generate_stream_end()
                self.dispatchStreamEventIfActive(sessionId) { eventSink(FlutterEndOfEventStream) }
            } else {
                let stopReason = llama_get_last_stop_reason()
                if stopReason == 1 {
                    if !batch.isEmpty {
                        let toSend = batch
                        self.dispatchStreamEventIfActive(sessionId) { eventSink(toSend) }
                    }
                    self.dispatchStreamEventIfActive(sessionId) {
                        eventSink(FlutterError(
                            code: "MEMORY_PRESSURE",
                            message: "Generation stopped to avoid running out of memory.",
                            details: nil
                        ))
                    }
                } else if stopReason == 2 || thermalStop {
                    if !batch.isEmpty {
                        let toSend = batch
                        self.dispatchStreamEventIfActive(sessionId) { eventSink(toSend) }
                    }
                    let code = thermalStop ? "THERMAL_PRESSURE" : "GENERATION_FAILED"
                    let message = thermalStop
                        ? "Generation stopped because the device reached critical thermal pressure."
                        : "Generation failed inside the native decoder."
                    self.dispatchStreamEventIfActive(sessionId) {
                        eventSink(FlutterError(
                            code: code,
                            message: message,
                            details: nil
                        ))
                    }
                }
                llama_generate_stream_end()
            }

            // Release background task — generation is done.
            if self.bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(self.bgTaskID)
                self.bgTaskID = .invalid
            }
        }
    }
    
    // MARK: - Unload Model
    
    private func unloadModel(result: @escaping FlutterResult) {
        if modelLoaded {
            llama_cpp_bridge_free_model()
            modelLoaded = false
            modelPath = nil
            NSLog("[FlutterLlama] Model unloaded")
        }
        result(nil)
    }
    
    // MARK: - Get Model Info
    
    private func getModelInfo(result: @escaping FlutterResult) {
        guard modelLoaded, let modelPath = modelPath else {
            result(nil)
            return
        }
        
        var nParams: Int64 = 0
        var nLayers: Int32 = 0
        var contextSize: Int32 = 0
        
        llama_get_model_info(&nParams, &nLayers, &contextSize)
        
        let info: [String: Any] = [
            "modelPath": modelPath,
            "nParams": nParams,
            "nLayers": nLayers,
            "contextSize": contextSize
        ]
        
        result(info)
    }
    
    // MARK: - Device Capabilities

    private func getDeviceCapabilities(result: @escaping FlutterResult) {
        let totalRam = Int64(ProcessInfo.processInfo.physicalMemory)
        let cpuCount = Int32(ProcessInfo.processInfo.processorCount)
        result([
            "totalRamBytes": totalRam,
            "cpuCount": cpuCount,
        ])
    }

    private func getRuntimeHealth(result: @escaping FlutterResult) {
        result([
            "platform": "ios",
            "totalRamBytes": Int64(ProcessInfo.processInfo.physicalMemory),
            "availableMemoryBytes": Int64(llama_get_available_memory()),
            "cpuCount": Int32(ProcessInfo.processInfo.processorCount),
            "lowMemory": llama_get_available_memory() < 220_000_000,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "androidGpuSupported": false,
        ])
    }

    // MARK: - OCR (iOS Vision framework — fully on-device)

    private func ocrImage(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let imagePath = args["path"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "path required", details: nil))
            return
        }
        queue.async {
            // UIImage(contentsOfFile:) skips the intermediate Data allocation
            // that UIImage(data:) requires, halving peak memory for large images.
            guard let source = UIImage(contentsOfFile: imagePath) else {
                DispatchQueue.main.async { result("") }
                return
            }
            // Downscale to 800 px on the longest side before passing to Vision.
            // Text is recognisable at this resolution and the CGImage footprint
            // drops from ~6.5 MB (1280 px) to ~2.5 MB, reducing OOM risk when
            // an LLM is simultaneously resident in memory.
            let maxDim: CGFloat = 800
            let sz = source.size
            let scale = min(maxDim / sz.width, maxDim / sz.height, 1.0)
            let renderSize = scale < 1.0
                ? CGSize(width: (sz.width  * scale).rounded(),
                         height: (sz.height * scale).rounded())
                : sz
            let renderer = UIGraphicsImageRenderer(size: renderSize)
            let scaled = renderer.image { _ in
                source.draw(in: CGRect(origin: .zero, size: renderSize))
            }
            guard let cgImage = scaled.cgImage else {
                DispatchQueue.main.async { result("") }
                return
            }
            let request = VNRecognizeTextRequest { req, _ in
                let text = (req.results as? [VNRecognizedTextObservation])?
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n") ?? ""
                DispatchQueue.main.async { result(text) }
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do { try handler.perform([request]) } catch {
                DispatchQueue.main.async { result("") }
            }
        }
    }

    // MARK: - PDF text extraction (iOS PDFKit — fully on-device)

    private func extractPdfText(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let pdfPath = args["path"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "path required", details: nil))
            return
        }
        queue.async {
            guard let doc = PDFDocument(url: URL(fileURLWithPath: pdfPath)) else {
                DispatchQueue.main.async { result("") }
                return
            }
            var pages: [String] = []
            for i in 0 ..< doc.pageCount {
                if let page = doc.page(at: i), let text = page.string {
                    pages.append(text)
                }
            }
            let text = pages.joined(separator: "\n\n")
            DispatchQueue.main.async { result(text) }
        }
    }

    // MARK: - Stop Generation

    private func stopGeneration(result: @escaping FlutterResult) {
        shouldStop = true
        llama_stop_generation()
        result(nil)
    }

    // MARK: - Audio Recording & Classification

    private func startAudioRecording(result: @escaping FlutterResult) {
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard let self else { return }
            guard granted else {
                DispatchQueue.main.async {
                    result(FlutterError(code: "NO_PERMISSION", message: "Microphone permission denied", details: nil))
                }
                return
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.record, mode: .measurement, options: .duckOthers)
                try session.setActive(true, options: .notifyOthersOnDeactivation)

                let engine = AVAudioEngine()
                let inputFormat = engine.inputNode.outputFormat(forBus: 0)
                guard let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1) else {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "FORMAT_ERROR", message: "Cannot create audio format", details: nil))
                    }
                    return
                }

                self.recordedSamples = []
                self.isRecording = true

                engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buf, _ in
                    guard let self, self.isRecording else { return }
                    let frameCount = AVAudioFrameCount(
                        targetFormat.sampleRate / inputFormat.sampleRate * Double(buf.frameLength)
                    )
                    guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(frameCount, 1)),
                          let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else { return }
                    var error: NSError?
                    var inputConsumed = false
                    converter.convert(to: converted, error: &error) { _, outStatus in
                        if inputConsumed { outStatus.pointee = .noDataNow; return nil }
                        outStatus.pointee = .haveData
                        inputConsumed = true
                        return buf
                    }
                    if error == nil, let ch = converted.floatChannelData {
                        let count = Int(converted.frameLength)
                        let slice = Array(UnsafeBufferPointer(start: ch[0], count: count))
                        self.recordedSamples.append(contentsOf: slice)
                    }
                }
                try engine.start()
                self.audioEngine = engine
                DispatchQueue.main.async { result(nil) }
            } catch {
                DispatchQueue.main.async {
                    result(FlutterError(code: "RECORD_ERROR", message: error.localizedDescription, details: nil))
                }
            }
        }
    }

    private func stopAndClassify(topK: Int, result: @escaping FlutterResult) {
        isRecording = false
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false)

        let samples = recordedSamples
        recordedSamples = []

        guard !samples.isEmpty else {
            result(FlutterError(code: "NO_AUDIO", message: "No audio recorded", details: nil))
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            let (predictions, err) = self.classifier.classify(samples: samples, topK: topK)
            DispatchQueue.main.async {
                if let err {
                    result(FlutterError(code: "CLASSIFY_ERROR", message: err, details: nil))
                } else {
                    let out = predictions.map { ["label": $0.label, "prob": $0.prob] as [String: Any] }
                    result(out)
                }
            }
        }
    }

    private func classifyFile(path: String, topK: Int, result: @escaping FlutterResult) {
        queue.async { [weak self] in
            guard let self else { return }
            let url = URL(fileURLWithPath: path)
            do {
                guard let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1) else {
                    throw NSError(domain: "AudioFormat", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "Cannot create 22050 Hz mono format"])
                }
                let file = try AVAudioFile(forReading: url)
                guard let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat) else {
                    throw NSError(domain: "Resample", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "Cannot create audio converter"])
                }

                // Read in chunks — avoids over-allocating for compressed formats (MP3/AAC)
                // where file.length may not reflect the true PCM frame count.
                // Cap at 30 s of output audio to prevent OOM on long recordings.
                let chunkFrames: AVAudioFrameCount = 8192
                let maxOutputFrames = Int(22050 * 30)
                var allSamples: [Float] = []
                allSamples.reserveCapacity(maxOutputFrames)

                guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: chunkFrames) else {
                    throw NSError(domain: "AudioBuffer", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "Cannot allocate input chunk buffer"])
                }

                let outCapacity = AVAudioFrameCount(
                    Double(chunkFrames) * targetFormat.sampleRate / file.processingFormat.sampleRate
                ) + 1
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat,
                                                    frameCapacity: outCapacity) else {
                    throw NSError(domain: "AudioBuffer", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Cannot allocate output chunk buffer"])
                }

                while allSamples.count < maxOutputFrames {
                    inBuf.frameLength = 0
                    do { try file.read(into: inBuf, frameCount: chunkFrames) } catch { break }
                    if inBuf.frameLength == 0 { break }

                    outBuf.frameLength = 0
                    var inputConsumed = false
                    converter.convert(to: outBuf, error: nil) { _, outStatus in
                        if inputConsumed { outStatus.pointee = .noDataNow; return nil }
                        outStatus.pointee = .haveData
                        inputConsumed = true
                        return inBuf
                    }
                    if let ch = outBuf.floatChannelData, outBuf.frameLength > 0 {
                        allSamples.append(contentsOf:
                            UnsafeBufferPointer(start: ch[0], count: Int(outBuf.frameLength)))
                    }
                }

                guard !allSamples.isEmpty else {
                    throw NSError(domain: "Audio", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "No audio data read from file"])
                }

                let (predictions, err) = self.classifier.classify(samples: allSamples, topK: topK)
                DispatchQueue.main.async {
                    if let err {
                        result(FlutterError(code: "CLASSIFY_ERROR", message: err, details: nil))
                    } else {
                        let out = predictions.map { ["label": $0.label, "prob": $0.prob] as [String: Any] }
                        result(out)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    result(FlutterError(code: "FILE_ERROR", message: error.localizedDescription, details: nil))
                }
            }
        }
    }
}

// MARK: - CoreML stream handler (separate object so plugin doesn't need dual protocol conformance)

@available(iOS 13.0, *)
final class _CoreMLStreamHandler: NSObject, FlutterStreamHandler {
    weak var plugin: FlutterLlamaPlugin?
    var pendingArgs: [String: Any]?

    init(plugin: FlutterLlamaPlugin) { self.plugin = plugin }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        guard let plugin else { return nil }
        if let args = pendingArgs {
            pendingArgs = nil
            plugin.coreML.shouldStop = false
            startGeneration(args: args, sink: events, plugin: plugin)
        }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        plugin?.coreML.shouldStop = true
        return nil
    }

    private func startGeneration(args: [String: Any], sink: @escaping FlutterEventSink, plugin: FlutterLlamaPlugin) {
        let prompt    = args["prompt"] as? String ?? ""
        let maxTokens = args["maxTokens"] as? Int ?? 512
        let temp      = Float((args["temperature"] as? Double) ?? 0.8)

        plugin.queue.async {
            plugin.coreML.shouldStop = false
            let err = plugin.coreML.generateStream(
                prompt: prompt,
                maxTokens: maxTokens,
                temperature: temp
            ) { piece in
                DispatchQueue.main.async { sink(piece) }
            }

            DispatchQueue.main.async {
                if let err {
                    sink(FlutterError(code: "COREML_GENERATE_FAILED", message: err, details: nil))
                }
                sink(FlutterEndOfEventStream)
            }
        }
    }
}

// MARK: - C++ Bridge Function Declarations

// These functions will be implemented in llama_cpp_bridge.cpp
@_silgen_name("llama_init_model")
func llama_init_model(
    _ modelPath: UnsafePointer<CChar>,
    _ nThreads: Int32,
    _ nGpuLayers: Int32,
    _ contextSize: Int32,
    _ batchSize: Int32,
    _ physicalBatchSize: Int32,
    _ useGpu: Bool,
    _ verbose: Bool,
    _ flashAttention: Bool,
    _ keyCacheType: Int32,
    _ valueCacheType: Int32,
    _ useMemoryLock: Bool,
    _ useMemoryMapping: Bool
) -> Bool

@_silgen_name("llama_generate")
func llama_generate(
    _ prompt: UnsafePointer<CChar>,
    _ temperature: Float,
    _ topP: Float,
    _ topK: Int32,
    _ maxTokens: Int32,
    _ repeatPenalty: Float,
    _ output: UnsafeMutablePointer<CChar>,
    _ outputSize: Int32,
    _ tokensGenerated: UnsafeMutablePointer<Int32>
) -> Bool

@_silgen_name("llama_generate_stream_init")
func llama_generate_stream_init(
    _ prompt: UnsafePointer<CChar>,
    _ temperature: Float,
    _ topP: Float,
    _ topK: Int32,
    _ maxTokens: Int32,
    _ repeatPenalty: Float,
    _ minP: Float,
    _ useMirostat: Bool,
    _ mirostatTau: Float,
    _ mirostatEta: Float,
    _ useDynatemp: Bool,
    _ dynatempRange: Float
) -> Bool

@_silgen_name("llama_generate_stream_next")
func llama_generate_stream_next(
    _ output: UnsafeMutablePointer<CChar>,
    _ outputSize: Int32
) -> Bool

@_silgen_name("llama_generate_stream_end")
func llama_generate_stream_end()

@_silgen_name("llama_get_last_stop_reason")
func llama_get_last_stop_reason() -> Int32

@_silgen_name("llama_get_model_info")
func llama_get_model_info(
    _ nParams: UnsafeMutablePointer<Int64>,
    _ nLayers: UnsafeMutablePointer<Int32>,
    _ contextSize: UnsafeMutablePointer<Int32>
)

@_silgen_name("llama_count_tokens")
func llama_count_tokens(_ prompt: UnsafePointer<CChar>) -> Int32

@_silgen_name("llama_free_model")
func llama_cpp_bridge_free_model()

@_silgen_name("llama_stop_generation")
func llama_stop_generation()

@_silgen_name("llama_get_context_fill_pct")
func llama_get_context_fill_pct() -> Float

@_silgen_name("llama_set_n_threads_hint")
func llama_set_n_threads_hint(_ n: Int32)

@_silgen_name("llama_get_kv_bytes_per_token")
func llama_get_kv_bytes_per_token(_ keyType: Int32, _ valType: Int32) -> UInt64

@_silgen_name("llama_get_available_memory")
func llama_get_available_memory() -> UInt64

@_silgen_name("llama_get_memory_footprint")
func llama_get_memory_footprint() -> UInt64

@_silgen_name("llama_get_jetsam_limit")
func llama_get_jetsam_limit() -> UInt64

@_silgen_name("llama_clear_kv_cache")
func llama_clear_kv_cache()

@_silgen_name("llama_get_tokens_per_sec")
func llama_get_tokens_per_sec() -> Double
