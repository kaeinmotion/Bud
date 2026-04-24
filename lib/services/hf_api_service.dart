import 'package:dio/dio.dart';
import '../models/hf_model.dart';

class HfApiService {
  static const _apiBase = 'https://huggingface.co/api';
  static const _maxBytes = 5 * 1024 * 1024 * 1024; // 5 GB

  Dio _buildDio({String? hfToken}) => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 15),
        headers: hfToken != null
            ? {'Authorization': 'Bearer $hfToken'}
            : null,
      ));

  Future<List<HfModel>> searchModels(String query, {String? hfToken}) async {
    final dio = _buildDio(hfToken: hfToken);
    final params = <String, dynamic>{
      'filter': 'gguf',
      'limit': '20',
      'sort': 'downloads',
      'direction': '-1',
    };
    if (query.isNotEmpty) params['search'] = query;

    final response = await dio.get<List<dynamic>>(
      '$_apiBase/models',
      queryParameters: params,
    );

    return (response.data ?? [])
        .map((e) => HfModel.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<HfModelFile>> getGgufFiles(String modelId, {String? hfToken}) async {
    final dio = _buildDio(hfToken: hfToken);
    final response = await dio.get<Map<String, dynamic>>(
      '$_apiBase/models/$modelId',
      queryParameters: {'blobs': 'true'},
    );

    final siblings = (response.data?['siblings'] as List<dynamic>?) ?? [];

    return siblings
        .cast<Map<String, dynamic>>()
        .where((s) {
          final name = s['rfilename'] as String? ?? '';
          final size = s['size'] as int? ?? 0;
          return name.endsWith('.gguf') && size > 0 && size <= _maxBytes;
        })
        .map((s) => HfModelFile(
              filename: s['rfilename'] as String,
              size: s['size'] as int,
            ))
        .toList();
  }

  /// Returns the best quantization file: prefers Q4_K_M, falls back to Q4_0,
  /// then the first available GGUF.
  Future<HfModelFile?> findQ4KM(String modelId, {String? hfToken}) async {
    final files = await getGgufFiles(modelId, hfToken: hfToken);
    if (files.isEmpty) return null;

    final q4km = files.where((f) => f.filename.contains('Q4_K_M'));
    if (q4km.isNotEmpty) return q4km.first;

    final q4 = files.where((f) => f.filename.contains('Q4_0'));
    if (q4.isNotEmpty) return q4.first;

    return files.first;
  }

  String downloadUrl(String modelId, String filename) =>
      'https://huggingface.co/$modelId/resolve/main/$filename';
}
