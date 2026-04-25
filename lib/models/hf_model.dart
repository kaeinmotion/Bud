class HfModel {
  final String id;
  final int downloads;
  final int likes;
  final List<String> tags;
  final bool isGated;

  const HfModel({
    required this.id,
    required this.downloads,
    required this.likes,
    required this.tags,
    this.isGated = false,
  });

  factory HfModel.fromJson(Map<String, dynamic> json) => HfModel(
        id: json['id'] as String,
        downloads: json['downloads'] as int? ?? 0,
        likes: json['likes'] as int? ?? 0,
        tags: (json['tags'] as List<dynamic>?)
                ?.map((e) => e as String)
                .toList() ??
            [],
        isGated: json['gated'] != null && json['gated'] != false,
      );
}

class HfModelFile {
  final String filename;
  final int size;

  const HfModelFile({required this.filename, required this.size});

  String get sizeLabel {
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    if (size >= gb) return '${(size / gb).toStringAsFixed(2)} GB';
    return '${(size / mb).toStringAsFixed(0)} MB';
  }
}
