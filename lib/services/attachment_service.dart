import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import '../models/attachment.dart';

class AttachmentService {
  static const _channel = MethodChannel('flutter_llama');
  static final _imagePicker = ImagePicker();

  static Future<Attachment?> pickImage({bool fromCamera = false}) async {
    final xf = await _imagePicker.pickImage(
      source: fromCamera ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 1280,
      maxHeight: 1280,
      imageQuality: 85,
    );
    if (xf == null) return null;
    // Stat the file for size; never load bytes into Dart heap.
    final fileSize = await File(xf.path).length();

    // Run OCR at pick-time. Native side downscales to 800px and runs Vision
    // on its own queue. Doing it here (LLM typically idle) avoids the
    // Vision-model + LLM concurrent residency that caused jetsam kills when
    // OCR ran inside sendMessage.
    String? extractedText;
    try {
      final ocr = await ocrImage(xf.path);
      if (ocr != null && ocr.trim().isNotEmpty) extractedText = ocr;
    } catch (_) {}

    return Attachment(
      kind: AttachmentKind.image,
      fileName: p.basename(xf.path),
      filePath: xf.path,
      extractedText: extractedText,
      fileSize: fileSize,
    );
  }

  static Future<Attachment?> pickDocument() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'txt', 'md', 'json', 'csv', 'docx'],
    );
    if (result == null || result.files.isEmpty) return null;
    final pf = result.files.first;
    final path = pf.path;
    if (path == null) return null;

    final file = File(path);
    final size = await file.length();
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');

    String? text;
    try {
      text = await _extractText(path, ext);
    } catch (_) {}

    return Attachment(
      kind: AttachmentKind.document,
      fileName: pf.name,
      filePath: path,
      extractedText: text,
      fileSize: size,
    );
  }

  // OCR via iOS Vision framework (built-in, no package needed).
  // Returns empty string when no text found, null on error.
  static Future<String?> ocrImage(String imagePath) async {
    try {
      final text = await _channel.invokeMethod<String>(
        'ocrImage',
        {'path': imagePath},
      );
      return text ?? '';
    } catch (_) {
      return null;
    }
  }

  // ── Text extraction ──────────────────────────────────────────────────────

  static Future<String> _extractText(String path, String ext) async {
    switch (ext) {
      case 'txt':
      case 'md':
      case 'json':
      case 'csv':
        return File(path).readAsString();
      case 'pdf':
        return _extractPdf(path);
      case 'docx':
        return _extractDocx(path);
      default:
        return File(path).readAsString();
    }
  }

  // PDF text extraction via iOS PDFKit (built-in, no package needed).
  static Future<String> _extractPdf(String path) async {
    try {
      final text = await _channel.invokeMethod<String>(
        'extractPdfText',
        {'path': path},
      );
      return text ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<String> _extractDocx(String path) async {
    final bytes = await File(path).readAsBytes();
    final archive = ZipDecoder().decodeBytes(Uint8List.fromList(bytes));
    final entry = archive.findFile('word/document.xml');
    if (entry == null) return '';
    final xml = String.fromCharCodes(entry.content as List<int>);
    final buf = StringBuffer();
    final paraRx = RegExp(r'<w:p[ >].*?</w:p>', dotAll: true);
    final textRx = RegExp(r'<w:t[^>]*>(.*?)</w:t>', dotAll: true);
    for (final para in paraRx.allMatches(xml)) {
      final line = textRx
          .allMatches(para.group(0)!)
          .map((m) => m.group(1)!)
          .join('');
      if (line.trim().isNotEmpty) buf.writeln(line);
    }
    return buf.toString();
  }
}
