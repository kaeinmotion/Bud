import 'dart:async';
import 'package:flutter/services.dart';

const _channel = MethodChannel('flutter_llama');
const _streamChannel = EventChannel('flutter_llama/coreml_stream');

class CoreMLService {
  bool _loaded = false;
  String? _loadedPath;

  bool get isLoaded => _loaded;
  String? get loadedPath => _loadedPath;

  /// Loads a .mlpackage or .mlmodel at [modelPath].
  /// Returns null on success, error string on failure.
  Future<String?> loadModel(String modelPath) async {
    if (_loaded) await unloadModel();
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'loadCoreMLModel',
        {'modelPath': modelPath},
      );
      _loaded = true;
      _loadedPath = modelPath;
      final hasTokenizer = result?['hasTokenizer'] as bool? ?? false;
      if (!hasTokenizer) {
        return 'Model loaded but tokenizer.json not found. '
            'Place tokenizer.json in the same folder as your .mlpackage file.';
      }
      return null;
    } on PlatformException catch (e) {
      return e.message ?? 'CoreML load failed';
    }
  }

  Future<void> unloadModel() async {
    await _channel.invokeMethod<void>('unloadCoreMLModel');
    _loaded = false;
    _loadedPath = null;
  }

  Future<void> stopGeneration() async {
    await _channel.invokeMethod<void>('stopCoreMLGeneration');
  }

  /// Streams generated text tokens for [prompt].
  Stream<String> chat(
    String prompt, {
    int maxTokens = 512,
    double temperature = 0.8,
  }) {
    if (!_loaded) throw StateError('No CoreML model loaded');

    final ctrl = StreamController<String>();

    _channel
        .invokeMethod<void>('generateCoreMLStream', {
      'prompt': prompt,
      'maxTokens': maxTokens,
      'temperature': temperature,
    })
        .then((_) {
      final sub = _streamChannel.receiveBroadcastStream().listen(
        (event) {
          if (event is String) ctrl.add(event);
        },
        onError: (e) => ctrl.addError(e),
        onDone: () => ctrl.close(),
        cancelOnError: true,
      );
      ctrl.onCancel = () {
        sub.cancel();
        stopGeneration();
      };
    }).catchError((e) {
      ctrl.addError(e);
      ctrl.close();
    });

    return ctrl.stream;
  }
}
