import 'package:flutter_test/flutter_test.dart';
import 'package:buds/services/device_service.dart';

void main() {
  group('DeviceCompat', () {
    test('canDownload is false when hasStorage is false', () {
      const c = DeviceCompat(
        hasStorage: false,
        isRiskyForRam: false,
        storageReason: 'Need 2.0 GB, only 0.5 GB free',
      );
      expect(c.canDownload, isFalse);
    });

    test('canDownload is true when hasStorage is true regardless of RAM risk', () {
      const c = DeviceCompat(
        hasStorage: true,
        isRiskyForRam: true,
        storageReason: null,
      );
      expect(c.canDownload, isTrue);
    });

    test('compatible() returns compatible DeviceCompat', () {
      final c = DeviceCompat.compatible();
      expect(c.canDownload, isTrue);
      expect(c.isRiskyForRam, isFalse);
    });

    test('fmt formats GB correctly', () {
      final result = DeviceCompat.fmt(2 * 1024 * 1024 * 1024);
      expect(result, contains('2.0 GB'));
    });

    test('fmt formats MB correctly', () {
      final result = DeviceCompat.fmt(512 * 1024 * 1024);
      expect(result, contains('512 MB'));
    });
  });
}
