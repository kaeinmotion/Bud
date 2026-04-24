import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'bud_storage.dart';

class DownloadProgress {
  final int received;
  final int total;

  const DownloadProgress({required this.received, required this.total});

  double get fraction => total > 0 ? received / total : 0.0;
  bool get isComplete => total > 0 && received >= total;
}

class ModelDownloader {
  final Dio _dio = Dio();
  CancelToken? _cancelToken;

  Stream<DownloadProgress> download({
    required String url,
    required String filename,
    String? subfolder,
  }) async* {
    final String savePath;
    if (subfolder != null) {
      savePath = await BudStorage.modelFilePath(subfolder, filename);
    } else {
      final docs = await getApplicationDocumentsDirectory();
      final otherDir = Directory('${docs.path}/Bud/Other');
      await otherDir.create(recursive: true);
      savePath = '${otherDir.path}/$filename';
    }

    _cancelToken = CancelToken();

    final existingFile = File(savePath);
    final resumeFrom = existingFile.existsSync() ? existingFile.lengthSync() : 0;

    final headers = <String, dynamic>{};
    if (resumeFrom > 0) headers['Range'] = 'bytes=$resumeFrom-';

    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
      ),
      cancelToken: _cancelToken,
    );

    int totalBytes;
    if (response.statusCode == 206) {
      final range = response.headers.value('content-range') ?? '';
      final total = range.contains('/') ? int.tryParse(range.split('/').last) : null;
      totalBytes = total ?? 0;
    } else {
      totalBytes = int.tryParse(
            response.headers.value(Headers.contentLengthHeader) ?? '',
          ) ??
          0;
    }

    final sink = existingFile.openWrite(
      mode: resumeFrom > 0 ? FileMode.append : FileMode.write,
    );

    var received = resumeFrom;

    try {
      await for (final chunk in response.data!.stream) {
        sink.add(chunk);
        received += chunk.length;
        yield DownloadProgress(received: received, total: totalBytes);
      }
    } finally {
      await sink.close();
    }

    yield DownloadProgress(received: received, total: received);
  }

  Future<String> modelsDirectory() async {
    final dir = await BudStorage.budDir;
    return dir.path;
  }

  void cancel() {
    _cancelToken?.cancel('cancelled');
    _cancelToken = null;
  }
}
