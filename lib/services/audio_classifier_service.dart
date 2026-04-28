import 'package:flutter/services.dart';

class ClassificationResult {
  final String label;
  final double probability;
  const ClassificationResult({required this.label, required this.probability});
}

class AudioClassifierService {
  static const _channel = MethodChannel('flutter_llama');

  bool _loaded = false;
  bool get isLoaded => _loaded;
  List<String> _labels = [];
  List<String> get labels => List.unmodifiable(_labels);

  Future<String?> loadModel(String path) async {
    final err = await _channel.invokeMethod<String?>('loadClassifier', {'path': path});
    if (err == null) {
      _loaded = true;
      _labels = List<String>.from(
        await _channel.invokeMethod<List>('classifierLabels') ?? [],
      );
    }
    return err;
  }

  Future<void> unloadModel() async {
    await _channel.invokeMethod('unloadClassifier');
    _loaded = false;
    _labels = [];
  }

  Future<void> startRecording() async {
    await _channel.invokeMethod('startRecording');
  }

  Future<List<ClassificationResult>> stopAndClassify({int topK = 5}) async {
    final raw = await _channel.invokeMethod<List>('stopAndClassify', {'topK': topK});
    return _parseResults(raw);
  }

  Future<List<ClassificationResult>> classifyFile(String path, {int topK = 5}) async {
    final raw = await _channel.invokeMethod<List>('classifyFile', {'path': path, 'topK': topK});
    return _parseResults(raw);
  }

  List<ClassificationResult> _parseResults(List<dynamic>? raw) =>
      (raw ?? []).map((e) {
        final m = Map<String, dynamic>.from(e as Map);
        return ClassificationResult(
          label: m['label'] as String,
          probability: (m['prob'] as num).toDouble(),
        );
      }).toList();
}
