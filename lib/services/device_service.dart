import 'dart:io';
import 'package:disk_space/disk_space.dart';

class DeviceCompat {
  final bool hasStorage;
  final bool isRiskyForRam;
  final String? storageReason;

  const DeviceCompat({
    required this.hasStorage,
    required this.isRiskyForRam,
    this.storageReason,
  });

  bool get canDownload => hasStorage;

  factory DeviceCompat.compatible() =>
      const DeviceCompat(hasStorage: true, isRiskyForRam: false);

  static String fmt(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

class DeviceService {
  static const _iosRamWarnBytes = 1500 * 1024 * 1024;
  static const _storageFactor = 1.25;

  Future<DeviceCompat> check(int modelSizeBytes) async {
    final freeMb = await DiskSpace.getFreeDiskSpace;
    final freeBytes = freeMb != null ? (freeMb * 1024 * 1024).toInt() : null;

    final required = (modelSizeBytes * _storageFactor).toInt();
    final hasStorage = freeBytes != null && freeBytes >= required;
    final storageReason = hasStorage
        ? null
        : freeBytes != null
            ? 'Need ${DeviceCompat.fmt(required)}, only ${DeviceCompat.fmt(freeBytes)} free'
            : 'Could not read free storage';

    final isRiskyForRam =
        Platform.isIOS && modelSizeBytes > _iosRamWarnBytes;

    return DeviceCompat(
      hasStorage: hasStorage,
      isRiskyForRam: isRiskyForRam,
      storageReason: storageReason,
    );
  }
}
