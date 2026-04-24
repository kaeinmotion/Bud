import 'dart:convert';

class LocalModel {
  final String modelId;
  final String filename;
  final String localPath;
  final int size;
  final DateTime downloadedAt;

  const LocalModel({
    required this.modelId,
    required this.filename,
    required this.localPath,
    required this.size,
    required this.downloadedAt,
  });

  Map<String, dynamic> toJson() => {
        'modelId': modelId,
        'filename': filename,
        'localPath': localPath,
        'size': size,
        'downloadedAt': downloadedAt.toIso8601String(),
      };

  factory LocalModel.fromJson(Map<String, dynamic> json) => LocalModel(
        modelId: json['modelId'] as String,
        filename: json['filename'] as String,
        localPath: json['localPath'] as String,
        size: json['size'] as int,
        downloadedAt: DateTime.parse(json['downloadedAt'] as String),
      );

  LocalModel copyWith({String? localPath}) => LocalModel(
        modelId: modelId,
        filename: filename,
        localPath: localPath ?? this.localPath,
        size: size,
        downloadedAt: downloadedAt,
      );

  String get sizeLabel {
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    if (size >= gb) return '${(size / gb).toStringAsFixed(2)} GB';
    return '${(size / mb).toStringAsFixed(0)} MB';
  }

  static List<LocalModel> listFromJson(String source) {
    final list = jsonDecode(source) as List<dynamic>;
    return list.map((e) => LocalModel.fromJson(e as Map<String, dynamic>)).toList();
  }

  static String listToJson(List<LocalModel> models) =>
      jsonEncode(models.map((m) => m.toJson()).toList());
}
