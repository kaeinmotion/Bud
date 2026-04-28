import Accelerate
import CoreML
import Foundation

// MARK: - BPE Tokenizer

/// Byte-level BPE tokenizer compatible with HuggingFace tokenizer.json format.
/// Handles GPT-2 / LLaMA / Qwen style tokenization.
@available(iOS 13.0, *)
final class BPETokenizer {
    private let vocab: [String: Int32]
    private let decodeVocab: [Int32: String]
    private let merges: [String: Int]     // "a b" → merge priority (lower = earlier)
    private let byteToUnicode: [UInt8: UInt32]
    private let unicodeToByte: [UInt32: UInt8]
    private let addedTokens: [String: Int32]
    let bosToken: Int32?
    let eosToken: Int32?

    init?(at url: URL) {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var btu = [UInt8: UInt32]()
        var utb = [UInt32: UInt8]()
        // Standard GPT-2 byte-to-unicode mapping
        var bs = [Int]()
        for b in 33...126 { bs.append(b) }
        for b in 161...172 { bs.append(b) }
        for b in 174...255 { bs.append(b) }
        var cs = bs
        var n = 0
        for b in 0...255 {
            if !bs.contains(b) {
                bs.append(b)
                cs.append(256 + n)
                n += 1
            }
        }
        for (b, c) in zip(bs, cs) {
            btu[UInt8(b)] = UInt32(c)
            utb[UInt32(c)] = UInt8(b)
        }
        byteToUnicode = btu
        unicodeToByte = utb

        // Added tokens (special tokens: BOS, EOS, PAD, etc.)
        var added = [String: Int32]()
        if let tokenList = json["added_tokens"] as? [[String: Any]] {
            for t in tokenList {
                if let content = t["content"] as? String, let id = t["id"] as? Int {
                    added[content] = Int32(id)
                }
            }
        }
        addedTokens = added

        // Model vocab + merges
        guard let model = json["model"] as? [String: Any] else { return nil }

        var v = [String: Int32]()
        var dv = [Int32: String]()
        if let vocabDict = model["vocab"] as? [String: Int] {
            for (token, id) in vocabDict {
                v[token] = Int32(id)
                dv[Int32(id)] = token
            }
        }
        for (content, id) in added {
            v[content] = id
            dv[id] = content
        }
        vocab = v
        decodeVocab = dv

        var m = [String: Int]()
        if let mergeList = model["merges"] as? [String] {
            for (priority, pair) in mergeList.enumerated() {
                m[pair] = priority
            }
        }
        merges = m

        // Detect BOS/EOS
        let bosKeys = ["<|begin_of_text|>", "<s>", "<bos>", "[BOS]"]
        let eosKeys = ["<|eot_id|>", "<|end_of_text|>", "</s>", "<eos>", "[EOS]"]
        bosToken = bosKeys.compactMap { added[$0] }.first
        eosToken = eosKeys.compactMap { added[$0] }.first
    }

    func encode(_ text: String, addBos: Bool = true) -> [Int32] {
        // Split on special tokens first
        var segments: [(String, Bool)] = [(text, false)]  // (text, isSpecial)
        for (special, _) in addedTokens where vocab[special] != nil {
            var next = [(String, Bool)]()
            for (seg, isSpecial) in segments {
                if isSpecial {
                    next.append((seg, true))
                } else {
                    let parts = seg.components(separatedBy: special)
                    for (i, part) in parts.enumerated() {
                        if !part.isEmpty { next.append((part, false)) }
                        if i < parts.count - 1 { next.append((special, true)) }
                    }
                }
            }
            segments = next
        }

        var ids = [Int32]()
        if addBos, let bos = bosToken { ids.append(bos) }

        for (seg, isSpecial) in segments {
            if isSpecial {
                if let id = vocab[seg] { ids.append(id) }
            } else {
                ids.append(contentsOf: bpeEncode(seg))
            }
        }
        return ids
    }

    private func bpeEncode(_ text: String) -> [Int32] {
        guard !text.isEmpty else { return [] }

        // Convert bytes → unicode characters per GPT-2 mapping
        let bytes = Array(text.utf8)
        var word = bytes.compactMap { byteToUnicode[$0].map { String(UnicodeScalar($0)!) } }
        guard !word.isEmpty else { return [] }

        word = bpe(word)
        return word.compactMap { vocab[$0] }
    }

    private func bpe(_ tokens: [String]) -> [String] {
        var word = tokens
        while word.count > 1 {
            var bestPriority = Int.max
            var bestIdx = -1
            for i in 0..<(word.count - 1) {
                let pair = "\(word[i]) \(word[i+1])"
                if let p = merges[pair], p < bestPriority {
                    bestPriority = p
                    bestIdx = i
                }
            }
            if bestIdx == -1 { break }
            let merged = word[bestIdx] + word[bestIdx + 1]
            word.remove(at: bestIdx + 1)
            word[bestIdx] = merged
        }
        return word
    }

    func decode(_ ids: [Int32]) -> String {
        var result = ""
        for id in ids {
            guard let token = decodeVocab[id] else { continue }
            // Try to decode as unicode-escaped bytes
            var bytes = [UInt8]()
            for scalar in token.unicodeScalars {
                if let byte = unicodeToByte[scalar.value] {
                    bytes.append(byte)
                } else {
                    // Literal unicode char
                    let s = String(scalar)
                    bytes.append(contentsOf: Array(s.utf8))
                }
            }
            result += String(bytes: bytes, encoding: .utf8) ?? token
        }
        return result
    }
}

// MARK: - Audio Feature Extractor

@available(iOS 13.0, *)
final class AudioFeatureExtractor {
    private let sampleRate: Float = 22050
    private let nMels: Int = 128
    private let nFft: Int = 2048
    private let hopLength: Int = 512
    private let fMin: Float = 20.0
    private let fMax: Float = 8000.0
    private let nFreqs: Int
    private var hannWindow: [Float]
    private var melFilterbank: [Float]
    private var dftSetup: vDSP_DFT_Setup?

    init() {
        nFreqs = nFft / 2 + 1
        hannWindow = [Float](repeating: 0, count: nFft)
        vDSP_hann_window(&hannWindow, vDSP_Length(nFft), Int32(vDSP_HANN_NORM))
        melFilterbank = AudioFeatureExtractor.buildMelFilterbank(
            nMels: 128, nFreqs: 1025, sampleRate: 22050, fMin: 20.0, fMax: 8000.0
        )
        dftSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(nFft), vDSP_DFT_Direction.FORWARD)
    }

    deinit { if let s = dftSetup { vDSP_DFT_DestroySetup(s) } }

    // Output shape: [1, 3, 224, 224] matching SE-ResNet-152 input.
    // Mel spectrogram is computed, log-compressed, min-max normalized, bilinearly
    // resized to 224×224, replicated to 3 channels, then ImageNet-normalized.
    func melSpectrogram(samples: [Float]) -> MLMultiArray? {
        guard samples.count >= nFft, let setup = dftSetup else { return nil }
        let nFrames = (samples.count - nFft) / hopLength + 1
        guard nFrames > 0 else { return nil }

        // Step 1: compute raw mel spectrogram [nMels × nFrames]
        var spectrogram = [Float](repeating: 0, count: nMels * nFrames)
        var realIn  = [Float](repeating: 0, count: nFft)
        var imagIn  = [Float](repeating: 0, count: nFft)
        var realOut = [Float](repeating: 0, count: nFft)
        var imagOut = [Float](repeating: 0, count: nFft)
        var power   = [Float](repeating: 0, count: nFreqs)
        var melCol  = [Float](repeating: 0, count: nMels)

        for frame in 0..<nFrames {
            let start = frame * hopLength
            var windowed = [Float](repeating: 0, count: nFft)
            vDSP_vmul(Array(samples[start..<(start + nFft)]), 1, hannWindow, 1, &windowed, 1, vDSP_Length(nFft))
            realIn = windowed
            imagIn = [Float](repeating: 0, count: nFft)
            vDSP_DFT_Execute(setup, &realIn, &imagIn, &realOut, &imagOut)
            for i in 0..<nFreqs { power[i] = realOut[i] * realOut[i] + imagOut[i] * imagOut[i] }
            vDSP_mmul(melFilterbank, 1, power, 1, &melCol, 1, vDSP_Length(nMels), 1, vDSP_Length(nFreqs))
            for i in 0..<nMels { spectrogram[i * nFrames + frame] = logf(max(melCol[i], 1e-6)) }
        }

        // Step 2: min-max normalize to [0, 1]
        var minVal: Float = 0, maxVal: Float = 0
        vDSP_minv(spectrogram, 1, &minVal, vDSP_Length(spectrogram.count))
        vDSP_maxv(spectrogram, 1, &maxVal, vDSP_Length(spectrogram.count))
        let range = max(maxVal - minVal, 1e-6)
        var shifted = spectrogram.map { $0 - minVal }
        var normalized = [Float](repeating: 0, count: spectrogram.count)
        var divisor = range
        vDSP_vsdiv(&shifted, 1, &divisor, &normalized, 1, vDSP_Length(spectrogram.count))

        // Step 3: bilinear resize [nMels × nFrames] → [224 × 224]
        let outH = 224, outW = 224
        var resized = [Float](repeating: 0, count: outH * outW)
        let scaleY = Float(nMels)  / Float(outH)
        let scaleX = Float(nFrames) / Float(outW)
        for oy in 0..<outH {
            let fy = (Float(oy) + 0.5) * scaleY - 0.5
            let y0 = max(0, min(nMels - 1,  Int(fy)))
            let y1 = max(0, min(nMels - 1,  y0 + 1))
            let dy = max(0, min(1, fy - Float(y0)))
            for ox in 0..<outW {
                let fx = (Float(ox) + 0.5) * scaleX - 0.5
                let x0 = max(0, min(nFrames - 1, Int(fx)))
                let x1 = max(0, min(nFrames - 1, x0 + 1))
                let dx = max(0, min(1, fx - Float(x0)))
                let v00 = normalized[y0 * nFrames + x0]
                let v01 = normalized[y0 * nFrames + x1]
                let v10 = normalized[y1 * nFrames + x0]
                let v11 = normalized[y1 * nFrames + x1]
                resized[oy * outW + ox] = v00*(1-dy)*(1-dx) + v01*(1-dy)*dx + v10*dy*(1-dx) + v11*dy*dx
            }
        }

        // Step 4: pack into [1, 3, 224, 224] with ImageNet normalization.
        // mean=[0.485, 0.456, 0.406], std=[0.229, 0.224, 0.225]
        let means: [Float] = [0.485, 0.456, 0.406]
        let stds:  [Float] = [0.229, 0.224, 0.225]
        let pixelCount = outH * outW
        guard let arr = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: outH), NSNumber(value: outW)], dataType: .float32
        ) else { return nil }
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: 3 * pixelCount)
        for c in 0..<3 {
            for i in 0..<pixelCount {
                ptr[c * pixelCount + i] = (resized[i] - means[c]) / stds[c]
            }
        }
        return arr
    }

    private static func buildMelFilterbank(nMels: Int, nFreqs: Int, sampleRate: Float, fMin: Float, fMax: Float) -> [Float] {
        func hzToMel(_ hz: Float) -> Float { 2595 * log10f(1 + hz / 700) }
        func melToHz(_ mel: Float) -> Float { 700 * (powf(10, mel / 2595) - 1) }
        let melMin = hzToMel(fMin), melMax = hzToMel(fMax)
        let melPts = (0..<(nMels + 2)).map { melToHz(melMin + Float($0) * (melMax - melMin) / Float(nMels + 1)) }
        let fftFreqs: [Float] = (0..<nFreqs).map { Float($0) * sampleRate / Float((nFreqs - 1) * 2) }
        var fb = [Float](repeating: 0, count: nMels * nFreqs)
        for m in 0..<nMels {
            let (left, center, right) = (melPts[m], melPts[m+1], melPts[m+2])
            for k in 0..<nFreqs {
                let f = fftFreqs[k]
                var w: Float = 0
                if f >= left && f <= center { w = (f - left) / max(center - left, 1e-10) }
                else if f > center && f <= right { w = (right - f) / max(right - center, 1e-10) }
                fb[m * nFreqs + k] = w
            }
        }
        return fb
    }
}

// MARK: - CoreML compile helper

/// Compiles an .mlpackage to .mlmodelc if needed, caching alongside the source.
/// Returns the compiled URL on success, or throws on failure.
@available(iOS 13.0, *)
private func compiledModelURL(for packageURL: URL) throws -> URL {
    let cacheURL = packageURL.deletingLastPathComponent()
        .appendingPathComponent(packageURL.deletingPathExtension().lastPathComponent + ".mlmodelc")
    if FileManager.default.fileExists(atPath: cacheURL.path) {
        return cacheURL
    }
    let tmp = try MLModel.compileModel(at: packageURL)
    try FileManager.default.moveItem(at: tmp, to: cacheURL)
    return cacheURL
}

// MARK: - Core ML LLM

/// Stateful Core ML language model bridge.
/// Supports any model whose primary output is logits over vocabulary.
@available(iOS 13.0, *)
final class CoreMLLLM {
    private var model: MLModel?
    private(set) var tokenizer: BPETokenizer?
    var shouldStop = false

    private var inputIdsName: String?
    private var logitsOutputName: String?
    private var vocabSize: Int?

    // Returns nil on success, error string on failure.
    func load(modelPath: String) -> String? {
        let packageURL = URL(fileURLWithPath: modelPath)
        let url: URL
        do {
            url = try compiledModelURL(for: packageURL)
        } catch {
            return "CoreML compile failed: \(error.localizedDescription)"
        }
        do {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = .all
            model = try MLModel(contentsOf: url, configuration: cfg)
        } catch {
            return "CoreML load failed: \(error.localizedDescription)"
        }

        guard let m = model else { return "CoreML model is nil after load" }

        // Discover input/output names
        let inputs = m.modelDescription.inputDescriptionsByName
        let outputs = m.modelDescription.outputDescriptionsByName

        for (name, desc) in inputs {
            let n = name.lowercased()
            if n.contains("input") || n.contains("token") || n.contains("ids") {
                if desc.type == .multiArray { inputIdsName = name; break }
            }
        }
        if inputIdsName == nil {
            inputIdsName = inputs.first(where: { $0.value.type == .multiArray })?.key
        }

        for (name, desc) in outputs {
            let n = name.lowercased()
            if n.contains("logit") || n.contains("score") || n.contains("output") {
                if desc.type == .multiArray { logitsOutputName = name; break }
            }
        }
        if logitsOutputName == nil {
            logitsOutputName = outputs.first(where: { $0.value.type == .multiArray })?.key
        }

        // Load tokenizer from model folder
        let folder = url.deletingLastPathComponent()
        for name in ["tokenizer.json", "../tokenizer.json"] {
            let tURL = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: tURL.path) {
                tokenizer = BPETokenizer(at: tURL)
                break
            }
        }

        return nil
    }

    func unload() {
        model = nil
        tokenizer = nil
        inputIdsName = nil
        logitsOutputName = nil
        vocabSize = nil
    }

    func generateStream(
        prompt: String,
        maxTokens: Int,
        temperature: Float,
        emit: @escaping (String) -> Void
    ) -> String? {
        guard let tokenizer else { return "tokenizer.json not found — place it next to the .mlpackage file" }
        guard model != nil, inputIdsName != nil, logitsOutputName != nil else {
            return "Model not ready — check that it exposes inputIds and logits outputs"
        }

        var context = tokenizer.encode(prompt, addBos: true)
        shouldStop = false

        for _ in 0..<maxTokens {
            if shouldStop { break }

            guard let logits = runModel(inputIds: context) else {
                return "Inference failed — model may use an unsupported interface"
            }

            if vocabSize == nil { vocabSize = logits.count }

            let next = sample(logits: logits, temperature: temperature)

            if let eos = tokenizer.eosToken, next == eos { break }

            let piece = tokenizer.decode([next])
            if !piece.isEmpty { emit(piece) }

            context.append(next)
            // Trim context to avoid OOM on long conversations (keep last 512 tokens)
            if context.count > 512 {
                let bos = tokenizer.bosToken
                context = context.suffix(511)
                if let b = bos { context.insert(b, at: 0) }
            }
        }

        return nil
    }

    // MARK: - Private inference

    private func runModel(inputIds: [Int32]) -> [Float]? {
        guard let model, let inputName = inputIdsName, let outputName = logitsOutputName else { return nil }

        let seqLen = inputIds.count
        guard let arr = try? MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32) else { return nil }
        for (i, id) in inputIds.enumerated() {
            arr[[0, i] as [NSNumber]] = NSNumber(value: id)
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inputName: arr]),
              let out = try? model.prediction(from: provider),
              let outArr = out.featureValue(for: outputName)?.multiArrayValue else { return nil }

        // Extract last-token logits
        // Shape is typically [1, seqLen, vocabSize]
        let shape = outArr.shape.map { $0.intValue }
        let rank = shape.count
        let vSize = shape[rank - 1]
        let lastSeqOffset = max(0, (rank >= 3 ? shape[rank - 2] - 1 : 0)) * vSize

        var logits = [Float](repeating: 0, count: vSize)
        let ptr = outArr.dataPointer.bindMemory(to: Float.self, capacity: outArr.count)
        for i in 0..<vSize {
            logits[i] = ptr[lastSeqOffset + i]
        }
        return logits
    }

    private func sample(logits: [Float], temperature: Float) -> Int32 {
        guard !logits.isEmpty else { return 0 }
        if temperature <= 0.01 {
            return Int32(logits.indices.max(by: { logits[$0] < logits[$1] }) ?? 0)
        }
        let t = temperature
        let maxVal = logits.max() ?? 0
        var exps = logits.map { expf(($0 - maxVal) / t) }
        let sum = exps.reduce(0, +)
        guard sum > 0 else { return Int32(logits.indices.max(by: { logits[$0] < logits[$1] }) ?? 0) }
        exps = exps.map { $0 / sum }
        var cum: Float = 0
        let r = Float.random(in: 0..<1)
        for (i, p) in exps.enumerated() {
            cum += p
            if r < cum { return Int32(i) }
        }
        return Int32(exps.count - 1)
    }
}

// MARK: - CoreML Audio Classifier

typealias ClassifyResult = (label: String, prob: Float)

@available(iOS 13.0, *)
final class CoreMLClassifier {
    private var model: MLModel?
    private let featureExtractor = AudioFeatureExtractor()
    private var inputName: String?
    private var outputName: String?
    // true when outputName points to a [String: Double] dictionary (coremltools ClassifierConfig)
    private var outputIsDictionary = false
    private(set) var classLabels: [String] = []

    // Returns nil on success, error string on failure.
    func load(modelPath: String) -> String? {
        let packageURL = URL(fileURLWithPath: modelPath)
        let url: URL
        do {
            url = try compiledModelURL(for: packageURL)
        } catch {
            return "CoreML classifier compile failed: \(error.localizedDescription)"
        }
        do {
            let cfg = MLModelConfiguration()
            // cpuAndGPU avoids Neural Engine OOM on first load of large models.
            cfg.computeUnits = .cpuAndGPU
            model = try MLModel(contentsOf: url, configuration: cfg)
        } catch {
            return "CoreML classifier load failed: \(error.localizedDescription)"
        }
        guard let m = model else { return "Model is nil after load" }

        // Discover input (first multiArray input).
        inputName = m.modelDescription.inputDescriptionsByName
            .first(where: { $0.value.type == .multiArray })?.key

        // Prefer dictionary output (coremltools ClassifierConfig exports classLabelProbs as
        // [String: Double] — labels are the keys, no separate labels file needed).
        let outputs = m.modelDescription.outputDescriptionsByName
        if let dictOut = outputs.first(where: { $0.value.type == .dictionary }) {
            outputName = dictOut.key
            outputIsDictionary = true
        } else {
            outputName = outputs.first(where: {
                let n = $0.key.lowercased()
                return n.contains("prob") || n.contains("score") || n.contains("logit") || n.contains("output")
            })?.key ?? outputs.first(where: { $0.value.type == .multiArray })?.key
            outputIsDictionary = false
        }

        // Load class labels (only needed for multiArray output path).
        if !outputIsDictionary {
            classLabels = CoreMLClassifier.findLabels(packageURL: packageURL, compiledURL: url, model: m)
        }

        return nil
    }

    func unload() {
        model = nil
        inputName = nil
        outputName = nil
        outputIsDictionary = false
        classLabels = []
    }

    // Searches every reasonable location for class label lists, in priority order.
    static func findLabels(packageURL: URL, compiledURL: URL, model: MLModel) -> [String] {
        // 1. Well-known text files in the .mlpackage itself (searched recursively).
        let labelFilenames = ["labels.txt", "classes.txt", "classnames.txt",
                              "class_names.txt", "label_map.txt", "categories.txt"]
        if let found = searchDirectory(packageURL, for: labelFilenames) { return found }

        // 2. Same filenames adjacent to the package (zip root) or compiled bundle.
        for base in [packageURL.deletingLastPathComponent(),
                     compiledURL.deletingLastPathComponent()] {
            for name in labelFilenames {
                if let labels = readLabelFile(base.appendingPathComponent(name)) { return labels }
            }
        }

        // 3. CoreML model metadata — try JSON array first, then comma-separated string.
        let metaKeys = ["classLabels", "classes", "labels", "class_labels"]
        for key in metaKeys {
            if let raw = model.modelDescription.metadata[MLModelMetadataKey(rawValue: key)] {
                if let arr = raw as? [String], !arr.isEmpty { return arr }
                if let str = raw as? String {
                    // Try JSON array: ["label1","label2",...]
                    if let data = str.data(using: .utf8),
                       let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
                       !arr.isEmpty { return arr }
                    // Try comma-separated
                    let parts = str.components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    if parts.count > 1 { return parts }
                }
            }
        }

        // 4. User-defined metadata dictionary embedded in model spec.
        if let userDefined = model.modelDescription.metadata[
                MLModelMetadataKey(rawValue: "com.apple.coreml.model.userDefinedMetadata")] as? [String: String] {
            for key in ["classLabels", "classes", "labels"] {
                if let str = userDefined[key] {
                    if let data = str.data(using: .utf8),
                       let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
                       !arr.isEmpty { return arr }
                    let parts = str.components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if parts.count > 1 { return parts }
                }
            }
        }

        // 5. Parse the raw CoreML model spec protobuf inside the .mlpackage.
        //    coremltools stores userDefined metadata as a string map in the spec.
        //    We scan for all string values that look like label lists.
        let specURL = packageURL
            .appendingPathComponent("Data/com.apple.CoreML/model.mlmodel")
        if let labels = labelsFromSpec(specURL) { return labels }

        return []
    }

    // Minimal protobuf scanner: extracts all length-prefixed UTF-8 strings from the
    // CoreML model spec binary and returns the first one that looks like a label list
    // (many newline-separated or comma-separated short tokens).
    private static func labelsFromSpec(_ specURL: URL) -> [String]? {
        guard let data = try? Data(contentsOf: specURL) else { return nil }
        var strings: [String] = []
        var i = data.startIndex

        func readVarint() -> Int? {
            var result = 0; var shift = 0
            while i < data.endIndex {
                let b = Int(data[i]); i = data.index(after: i)
                result |= (b & 0x7F) << shift
                if b & 0x80 == 0 { return result }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }

        while i < data.endIndex {
            guard let tag = readVarint() else { break }
            let wireType = tag & 0x7
            if wireType == 2 { // length-delimited
                guard let len = readVarint(), len > 0, len < 10_000_000 else {
                    _ = readVarint(); continue
                }
                let end = data.index(i, offsetBy: len, limitedBy: data.endIndex) ?? data.endIndex
                if let str = String(data: data[i..<end], encoding: .utf8), str.count > 10 {
                    strings.append(str)
                }
                i = end
            } else if wireType == 0 {
                _ = readVarint()
            } else if wireType == 5 {
                i = data.index(i, offsetBy: 4, limitedBy: data.endIndex) ?? data.endIndex
            } else if wireType == 1 {
                i = data.index(i, offsetBy: 8, limitedBy: data.endIndex) ?? data.endIndex
            } else { break }
        }

        // Find any string that looks like a newline-separated label list (≥10 entries).
        for str in strings {
            if str.hasPrefix("[") {
                if let d = str.data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: d) as? [String],
                   arr.count >= 2 { return arr }
            }
            let lines = str.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("{") && !$0.hasPrefix("<")
                          && $0.count < 120 }
            if lines.count >= 10 { return lines }
        }
        return nil
    }

    private static func searchDirectory(_ dir: URL, for names: [String]) -> [String]? {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]) else { return nil }
        for case let fileURL as URL in enumerator {
            let filename = fileURL.lastPathComponent.lowercased()
            if names.contains(filename) {
                if let labels = readLabelFile(fileURL) { return labels }
            }
        }
        return nil
    }

    private static func readLabelFile(_ url: URL) -> [String]? {
        guard let txt = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // Handle JSON arrays stored in .txt files
        if txt.hasPrefix("["),
           let data = txt.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
           !arr.isEmpty { return arr }
        let lines = txt.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        return lines.isEmpty ? nil : lines
    }

    // Converts an IEEE 754 half-precision bit pattern to Float32.
    private static func halfBitsToFloat(_ h: UInt16) -> Float {
        let sign = UInt32(h & 0x8000) << 16
        let exp16 = Int32((h >> 10) & 0x1F)
        let mant  = UInt32(h & 0x3FF)
        if exp16 == 0 {
            if mant == 0 { return Float(bitPattern: sign) }
            var m = mant << 1; var e: Int32 = 0
            while (m & 0x400) == 0 { m <<= 1; e += 1 }
            return Float(bitPattern: sign | UInt32(127 - 14 - e) << 23 | (m & 0x3FF) << 13)
        }
        if exp16 == 31 { return Float(bitPattern: sign | 0x7F800000 | mant << 13) }
        return Float(bitPattern: sign | UInt32(exp16 + 127 - 15) << 23 | mant << 13)
    }

    // Returns top-K results sorted by probability descending, or nil + error string.
    func classify(samples: [Float], topK: Int = 5) -> ([ClassifyResult], String?) {
        guard let model, let inputName, let outputName else {
            return ([], "Classifier not loaded")
        }
        guard let inputArray = featureExtractor.melSpectrogram(samples: samples) else {
            return ([], "Feature extraction failed")
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inputName: inputArray]),
              let out = try? model.prediction(from: provider) else {
            return ([], "Inference failed")
        }

        // --- Dictionary output path (coremltools ClassifierConfig) ---
        if outputIsDictionary,
           let dict = out.featureValue(for: outputName)?.dictionaryValue as? [String: NSNumber] {
            let sorted = dict.sorted { $0.value.doubleValue > $1.value.doubleValue }
            let results: [ClassifyResult] = sorted.prefix(topK).map {
                (label: $0.key, prob: Float($0.value.doubleValue))
            }
            return (results, nil)
        }

        // --- MultiArray output path ---
        guard let outArr = out.featureValue(for: outputName)?.multiArrayValue else {
            return ([], "Inference failed: unexpected output type")
        }

        let count = outArr.count

        // mlProgram models (CoreML 5+) output float16 by default.
        // MLMultiArrayDataType.float16 rawValue == 65568 (iOS 16+ symbol — compare by raw value).
        let floats: [Float]
        if outArr.dataType.rawValue == 65568 {
            let ptr = outArr.dataPointer.bindMemory(to: UInt16.self, capacity: count)
            floats = (0..<count).map { CoreMLClassifier.halfBitsToFloat(ptr[$0]) }
        } else {
            let ptr = outArr.dataPointer.bindMemory(to: Float.self, capacity: count)
            floats = Array(UnsafeBufferPointer(start: ptr, count: count))
        }

        var rawScores: [(idx: Int, score: Float)] = floats.enumerated().map { (idx: $0.offset, score: $0.element) }

        // Softmax to convert logits → probabilities.
        let maxS = rawScores.map { $0.score }.max() ?? 0
        var exps = rawScores.map { expf($0.score - maxS) }
        let sumE = exps.reduce(0, +)
        if sumE > 0 { exps = exps.map { $0 / sumE } }
        rawScores = rawScores.enumerated().map { (idx: $0.element.idx, score: exps[$0.offset]) }

        rawScores.sort { $0.score > $1.score }
        let results: [ClassifyResult] = rawScores.prefix(topK).map { item in
            let label = item.idx < classLabels.count ? classLabels[item.idx] : "Class \(item.idx)"
            return (label: label, prob: item.score)
        }
        return (results, nil)
    }
}
