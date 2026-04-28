import 'dart:convert';
import 'package:dio/dio.dart';

/// Talks to a llama.cpp server at http://HOST:PORT/completion.
/// Start the server with: ./llama-server -m model.gguf --host 0.0.0.0 --port 8080
class RemoteLlmService {
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 120),
  ));

  /// Returns true if a llama.cpp server is reachable at [address].
  Future<bool> testConnection(String address) async {
    try {
      final resp = await _dio.get('http://$address/health');
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Streams tokens from the remote llama.cpp server.
  /// Pass [imageBase64] to use multimodal inference (e.g. LLaVA via llama-server).
  Stream<String> chat(String prompt, String address, {String? imageBase64}) async* {
    final body = <String, dynamic>{
      'prompt': prompt,
      'stream': true,
      'n_predict': 512,
      'temperature': 0.8,
      'top_p': 0.95,
      'top_k': 40,
      'repeat_penalty': 1.1,
      if (imageBase64 != null)
        'image_data': [{'data': imageBase64, 'id': 12}],
    };
    final response = await _dio.post<ResponseBody>(
      'http://$address/completion',
      data: jsonEncode(body),
      options: Options(
        responseType: ResponseType.stream,
        headers: {'Content-Type': 'application/json'},
      ),
    );

    final stream = response.data!.stream;
    final buffer = StringBuffer();

    await for (final chunk in stream) {
      buffer.write(utf8.decode(chunk));
      final raw = buffer.toString();
      final lines = raw.split('\n');

      // Keep any incomplete line in the buffer.
      buffer.clear();
      if (!raw.endsWith('\n')) {
        buffer.write(lines.removeLast());
      }

      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final jsonStr = trimmed.startsWith('data: ')
            ? trimmed.substring(6)
            : trimmed;
        try {
          final obj = jsonDecode(jsonStr) as Map<String, dynamic>;
          final token = obj['content'] as String? ?? '';
          if (token.isNotEmpty) yield token;
          if (obj['stop'] == true) return;
        } catch (_) {
          // Malformed SSE line — skip.
        }
      }
    }
  }
}
