class LlamaConfig {
  final String modelPath;
  final int nThreads;
  final int nGpuLayers;
  final int contextSize;
  final int batchSize;
  final int physicalBatchSize;
  final bool useGpu;
  final bool verbose;
  final bool flashAttention;
  final int keyCacheType;
  final int valueCacheType;
  final bool useMemoryLock;
  final bool useMemoryMapping;

  const LlamaConfig({
    required this.modelPath,
    this.nThreads = 4,
    this.nGpuLayers = 0,
    this.contextSize = 2048,
    this.batchSize = 512,
    this.physicalBatchSize = 512,
    this.useGpu = true,
    this.verbose = false,
    this.flashAttention = false,
    this.keyCacheType = 8,   // GGML_TYPE_Q8_0 — 50% less KV memory than F16
    this.valueCacheType = 8, // GGML_TYPE_Q8_0
    this.useMemoryLock = false,
    this.useMemoryMapping = true,
  });

  Map<String, dynamic> toMap() {
    return {
      'modelPath': modelPath,
      'nThreads': nThreads,
      'nGpuLayers': nGpuLayers,
      'contextSize': contextSize,
      'batchSize': batchSize,
      'physicalBatchSize': physicalBatchSize,
      'useGpu': useGpu,
      'verbose': verbose,
      'flashAttention': flashAttention,
      'keyCacheType': keyCacheType,
      'valueCacheType': valueCacheType,
      'useMemoryLock': useMemoryLock,
      'useMemoryMapping': useMemoryMapping,
    };
  }

  LlamaConfig copyWith({
    String? modelPath,
    int? nThreads,
    int? nGpuLayers,
    int? contextSize,
    int? batchSize,
    int? physicalBatchSize,
    bool? useGpu,
    bool? verbose,
    bool? flashAttention,
    int? keyCacheType,
    int? valueCacheType,
    bool? useMemoryLock,
    bool? useMemoryMapping,
  }) {
    return LlamaConfig(
      modelPath: modelPath ?? this.modelPath,
      nThreads: nThreads ?? this.nThreads,
      nGpuLayers: nGpuLayers ?? this.nGpuLayers,
      contextSize: contextSize ?? this.contextSize,
      batchSize: batchSize ?? this.batchSize,
      physicalBatchSize: physicalBatchSize ?? this.physicalBatchSize,
      useGpu: useGpu ?? this.useGpu,
      verbose: verbose ?? this.verbose,
      flashAttention: flashAttention ?? this.flashAttention,
      keyCacheType: keyCacheType ?? this.keyCacheType,
      valueCacheType: valueCacheType ?? this.valueCacheType,
      useMemoryLock: useMemoryLock ?? this.useMemoryLock,
      useMemoryMapping: useMemoryMapping ?? this.useMemoryMapping,
    );
  }

  @override
  String toString() {
    return 'LlamaConfig(modelPath: $modelPath, nThreads: $nThreads, '
        'nGpuLayers: $nGpuLayers, contextSize: $contextSize, '
        'batchSize: $batchSize, physicalBatchSize: $physicalBatchSize, '
        'useGpu: $useGpu, flashAttention: $flashAttention)';
  }
}
