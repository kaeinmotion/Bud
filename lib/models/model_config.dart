import 'dart:convert';

class ModelConfig {
  static const currentSchemaVersion = 3;

  final String computeBackend;
  final int gpuLayers;
  final int contextSize;
  final int cpuThreads;
  final int batchSize;
  final int physicalBatchSize;
  final String flashAttention;
  final String keyCacheType;
  final String valueCacheType;
  final bool useMemoryLock;
  final bool memoryMapping;
  final int deviceRamBytes;
  final DateTime configuredAt;

  const ModelConfig({
    required this.computeBackend,
    required this.gpuLayers,
    required this.contextSize,
    required this.cpuThreads,
    required this.batchSize,
    required this.physicalBatchSize,
    required this.flashAttention,
    required this.keyCacheType,
    required this.valueCacheType,
    required this.useMemoryLock,
    required this.memoryMapping,
    required this.deviceRamBytes,
    required this.configuredAt,
  });

  ModelConfig copyWith({
    String? computeBackend,
    int? gpuLayers,
    int? contextSize,
    int? cpuThreads,
    int? batchSize,
    int? physicalBatchSize,
    String? flashAttention,
    String? keyCacheType,
    String? valueCacheType,
    bool? useMemoryLock,
    bool? memoryMapping,
    int? deviceRamBytes,
    DateTime? configuredAt,
  }) => ModelConfig(
    computeBackend: computeBackend ?? this.computeBackend,
    gpuLayers: gpuLayers ?? this.gpuLayers,
    contextSize: contextSize ?? this.contextSize,
    cpuThreads: cpuThreads ?? this.cpuThreads,
    batchSize: batchSize ?? this.batchSize,
    physicalBatchSize: physicalBatchSize ?? this.physicalBatchSize,
    flashAttention: flashAttention ?? this.flashAttention,
    keyCacheType: keyCacheType ?? this.keyCacheType,
    valueCacheType: valueCacheType ?? this.valueCacheType,
    useMemoryLock: useMemoryLock ?? this.useMemoryLock,
    memoryMapping: memoryMapping ?? this.memoryMapping,
    deviceRamBytes: deviceRamBytes ?? this.deviceRamBytes,
    configuredAt: configuredAt ?? this.configuredAt,
  );

  Map<String, dynamic> toJson() => {
    'computeBackend':    computeBackend,
    'gpuLayers':         gpuLayers,
    'contextSize':       contextSize,
    'cpuThreads':        cpuThreads,
    'batchSize':         batchSize,
    'physicalBatchSize': physicalBatchSize,
    'flashAttention':    flashAttention,
    'keyCacheType':      keyCacheType,
    'valueCacheType':    valueCacheType,
    'useMemoryLock':     useMemoryLock,
    'memoryMapping':     memoryMapping,
    'deviceRamBytes':    deviceRamBytes,
    'configuredAt':      configuredAt.toIso8601String(),
    'schemaVersion':     currentSchemaVersion,
  };

  factory ModelConfig.fromJson(Map<String, dynamic> j) => ModelConfig(
    computeBackend:    j['computeBackend']    as String,
    gpuLayers:         j['gpuLayers']         as int,
    contextSize:       j['contextSize']       as int,
    cpuThreads:        j['cpuThreads']        as int,
    batchSize:         j['batchSize']         as int,
    physicalBatchSize: j['physicalBatchSize'] as int,
    flashAttention:    j['flashAttention']    as String,
    keyCacheType:      j['keyCacheType']      as String,
    valueCacheType:    j['valueCacheType']    as String,
    useMemoryLock:     j['useMemoryLock']     as bool,
    memoryMapping:     j['memoryMapping']     as bool,
    deviceRamBytes:    j['deviceRamBytes']    as int,
    configuredAt:      DateTime.parse(j['configuredAt'] as String),
  );

  static ModelConfig? tryFromJson(String source) {
    try {
      return ModelConfig.fromJson(jsonDecode(source) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? tryDecode(String source) {
    try {
      return jsonDecode(source) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static ModelConfig? tryFromMap(Map<String, dynamic> source) {
    try {
      return ModelConfig.fromJson(source);
    } catch (_) {
      return null;
    }
  }

  String toJsonString() => const JsonEncoder.withIndent('  ').convert(toJson());
}
