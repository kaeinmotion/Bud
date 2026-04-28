import 'dart:typed_data';

enum AttachmentKind { image, document }

class Attachment {
  final AttachmentKind kind;
  final String fileName;
  final String filePath;
  final Uint8List? imageBytes;
  final String? extractedText;
  final int fileSize;

  const Attachment({
    required this.kind,
    required this.fileName,
    required this.filePath,
    this.imageBytes,
    this.extractedText,
    required this.fileSize,
  });

  Attachment copyWith({String? extractedText}) => Attachment(
        kind: kind,
        fileName: fileName,
        filePath: filePath,
        imageBytes: imageBytes,
        extractedText: extractedText ?? this.extractedText,
        fileSize: fileSize,
      );

  bool get isImage => kind == AttachmentKind.image;
  bool get isDocument => kind == AttachmentKind.document;

  String get ext {
    final dot = fileName.lastIndexOf('.');
    return dot == -1 ? '' : fileName.substring(dot + 1).toLowerCase();
  }

  String get formattedSize {
    if (fileSize < 1024) return '${fileSize}B';
    if (fileSize < 1048576) return '${(fileSize / 1024).toStringAsFixed(0)}KB';
    return '${(fileSize / 1048576).toStringAsFixed(1)}MB';
  }
}
