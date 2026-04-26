import 'package:dio/dio.dart';
import '../models/hf_model.dart';

class HfApiService {
  static const _apiBase = 'https://huggingface.co/api';
  static const _maxBytes = 5 * 1024 * 1024 * 1024; // 5 GB

  // Author → avatar URL cache, shared for the app session.
  static final _avatarCache = <String, Future<String?>>{};

  /// Returns the CDN avatar URL for [author] (user or org).
  /// Uses HF quicksearch API; result is cached per session.
  Future<String?> getAvatarUrl(String author) =>
      _avatarCache.putIfAbsent(author, () => _fetchAvatarUrl(author));

  Future<String?> _fetchAvatarUrl(String author) async {
    if (author.isEmpty || author == 'local') return null;
    final dio = _buildDio();
    try {
      final r = await dio.get<Map<String, dynamic>>(
        '$_apiBase/quicksearch',
        queryParameters: {'q': author},
        options: Options(receiveTimeout: const Duration(seconds: 8)),
      );
      final data = r.data;
      if (data == null) return null;

      // Search orgs first (orgs[].name), then users (users[].user)
      final orgs = (data['orgs'] as List<dynamic>?) ?? [];
      for (final o in orgs) {
        final m = o as Map<String, dynamic>;
        if ((m['name'] as String?)?.toLowerCase() == author.toLowerCase()) {
          return _resolveUrl(m['avatarUrl'] as String?);
        }
      }
      final users = (data['users'] as List<dynamic>?) ?? [];
      for (final u in users) {
        final m = u as Map<String, dynamic>;
        if ((m['user'] as String?)?.toLowerCase() == author.toLowerCase()) {
          return _resolveUrl(m['avatarUrl'] as String?);
        }
      }
    } catch (_) {}
    return null;
  }

  static String? _resolveUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    if (url.startsWith('/')) return 'https://huggingface.co$url';
    return url;
  }

  Dio _buildDio({String? hfToken}) => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 15),
        headers: hfToken != null
            ? {'Authorization': 'Bearer $hfToken'}
            : null,
      ));

  Future<List<HfModel>> searchModels(String query,
      {String? hfToken, int offset = 0}) async {
    final dio = _buildDio(hfToken: hfToken);
    final params = <String, dynamic>{
      'filter': 'gguf',
      'limit': '40',
      'sort': 'downloads',
      'direction': '-1',
      'skip': offset.toString(),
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

  Future<String?> getModelDescription(String modelId, {String? hfToken}) async {
    try {
      final dio = _buildDio(hfToken: hfToken);
      final r = await dio.get<String>(
        'https://huggingface.co/$modelId/raw/main/README.md',
        options: Options(
          receiveTimeout: const Duration(seconds: 10),
          responseType: ResponseType.plain,
        ),
      );
      return _parseReadme(r.data ?? '');
    } catch (_) {
      return null;
    }
  }

  static String? _parseReadme(String readme) {
    var text = readme.trim();
    // Strip YAML front matter
    if (text.startsWith('---')) {
      final end = text.indexOf('\n---', 3);
      if (end != -1) text = text.substring(end + 4).trim();
    }
    text = text
        .replaceAll('\r\n', '\n')
        .replaceAll(RegExp(r'<[^>]+>', dotAll: true), '')    // strip HTML tags
        .replaceAll(RegExp(r'^#+\s.*$', multiLine: true), '') // strip headings
        .replaceAll(RegExp(r'!\[.*?\]\(.*?\)'), '')           // strip images
        .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]+\)'), r'$1') // strip links, keep text
        .replaceAll(RegExp(r'[*_`]+'), '')                    // strip bold/italic/code
        .replaceAll(RegExp(r'^ {2,}', multiLine: true), '')  // strip leading spaces per line
        .replaceAll(RegExp(r' {2,}'), ' ')                   // collapse inline spaces
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')               // max 2 consecutive newlines
        .trim();
    // Drop lines that are only punctuation/dashes (table separators etc)
    text = text
        .split('\n')
        .where((l) => l.trim().isNotEmpty && !RegExp(r'^[-|=\s]+$').hasMatch(l.trim()))
        .join('\n')
        .trim();
    if (text.isEmpty) return null;
    return text;
  }

  String downloadUrl(String modelId, String filename) =>
      'https://huggingface.co/$modelId/resolve/main/$filename';
}
