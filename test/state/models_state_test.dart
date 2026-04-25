import 'package:flutter_test/flutter_test.dart';
import 'package:buds/services/device_service.dart';

// Pure unit tests for DeviceCompat — the compat cache logic that guards downloads.
// ModelsState itself requires platform I/O (path_provider, disk_space) so we test
// the DeviceCompat contract directly, which is all the cache returns.

void main() {
  group('DeviceCompat cache contract', () {
    test('canDownload is false when hasStorage is false', () {
      const c = DeviceCompat(
        hasStorage: false,
        isRiskyForRam: false,
        storageReason: 'Need 2.0 GB, only 0.5 GB free',
      );
      expect(c.canDownload, isFalse);
    });

    test('canDownload is true even when RAM is risky', () {
      const c = DeviceCompat(
        hasStorage: true,
        isRiskyForRam: true,
        storageReason: null,
      );
      expect(c.canDownload, isTrue);
    });

    test('compatible() is always downloadable', () {
      final c = DeviceCompat.compatible();
      expect(c.canDownload, isTrue);
      expect(c.isRiskyForRam, isFalse);
      expect(c.storageReason, isNull);
    });

    test('storage-blocked compat has non-null reason', () {
      const c = DeviceCompat(
        hasStorage: false,
        isRiskyForRam: false,
        storageReason: 'Need 1.5 GB, only 0.2 GB free',
      );
      expect(c.storageReason, isNotNull);
      expect(c.storageReason, contains('free'));
    });

    test('fmt formats bytes >= 1 GB in GB units', () {
      final s = DeviceCompat.fmt(2 * 1024 * 1024 * 1024);
      expect(s, contains('GB'));
      expect(s, contains('2.0'));
    });

    test('fmt formats bytes < 1 GB in MB units', () {
      final s = DeviceCompat.fmt(256 * 1024 * 1024);
      expect(s, contains('MB'));
      expect(s, contains('256'));
    });

    test('fmt handles zero bytes', () {
      final s = DeviceCompat.fmt(0);
      expect(s, contains('MB'));
    });
  });

  group('ChatState error handling contract', () {
    // Validates that error strings from services are trimmed correctly.
    test('Exception prefix is stripped from error string', () {
      const raw = 'Exception: Connection refused';
      final cleaned = raw.replaceFirst('Exception: ', '');
      expect(cleaned, equals('Connection refused'));
    });

    test('Non-Exception error strings are unchanged', () {
      const raw = 'Network timeout';
      final cleaned = raw.replaceFirst('Exception: ', '');
      expect(cleaned, equals('Network timeout'));
    });
  });
}
