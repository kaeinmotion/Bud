import 'dart:io';
import 'package:disk_space/disk_space.dart';
import 'package:flutter_llama/flutter_llama.dart';

class DeviceCompat {
  final bool hasStorage;
  final bool isRiskyForRam;
  final bool tooLargeForRam;
  final String? storageReason;

  const DeviceCompat({
    required this.hasStorage,
    required this.isRiskyForRam,
    required this.tooLargeForRam,
    this.storageReason,
  });

  bool get canDownload => hasStorage && !tooLargeForRam;

  factory DeviceCompat.compatible() =>
      const DeviceCompat(hasStorage: true, isRiskyForRam: false, tooLargeForRam: false);

  static String fmt(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
}

/// Device-tuned settings computed from hardware RAM + CPU count.
class OptimalSettings {
  final String computeBackend;
  final int gpuLayers;
  final int contextSize;
  final int cpuThreads;

  const OptimalSettings({
    required this.computeBackend,
    required this.gpuLayers,
    required this.contextSize,
    required this.cpuThreads,
  });
}

class DeviceService {
  static const _storageFactor = 1.25;
  // Warn when model exceeds 65% of device RAM — leaves room for OS + KV cache.
  static const _ramWarnFraction = 0.65;
  // OS + runtime overhead reserved from RAM for hard-block threshold.
  static const _osOverheadBytes = 1500 * 1024 * 1024; // 1.5 GB

  Future<DeviceCompat> check(int modelSizeBytes) async {
    final freeMb = await DiskSpace.getFreeDiskSpace;
    final freeBytes = freeMb != null ? (freeMb * 1024 * 1024).toInt() : null;

    final required = (modelSizeBytes * _storageFactor).toInt();
    final hasStorage = freeBytes != null && freeBytes >= required;
    final storageReason = hasStorage
        ? null
        : freeBytes != null
            ? 'Needs ${DeviceCompat.fmt(required)}, ${DeviceCompat.fmt(freeBytes)} free'
            : 'Storage unavailable';

    bool isRiskyForRam = false;
    bool tooLargeForRam = false;
    if (Platform.isIOS) {
      try {
        final caps = await FlutterLlama.instance.getDeviceCapabilities();
        final warnThreshold = (caps.totalRamBytes * _ramWarnFraction).toInt();
        isRiskyForRam = modelSizeBytes > warnThreshold;
        // Hard block: model exceeds usable RAM (total minus OS overhead).
        tooLargeForRam = modelSizeBytes > (caps.totalRamBytes - _osOverheadBytes);
      } catch (_) {
        // Fallback: warn models > 3 GB and hard-block > 5 GB if we can't read device RAM.
        isRiskyForRam = modelSizeBytes > 3 * 1024 * 1024 * 1024;
        tooLargeForRam = modelSizeBytes > 5 * 1024 * 1024 * 1024;
      }
    }

    return DeviceCompat(
      hasStorage: hasStorage,
      isRiskyForRam: isRiskyForRam,
      tooLargeForRam: tooLargeForRam,
      storageReason: storageReason,
    );
  }

  /// Returns hardware-tuned settings. Called once on first install.
  ///
  /// RAM tiers (Apple device mapping):
  ///   < 3 GB — old devices (A9/A10): CPU only, minimal context
  ///   3–4 GB — iPhone 11/12 mini: Metal, 512 context
  ///   4–6 GB — iPhone 12/13/14: Metal, 1024 context
  ///   6–8 GB — iPhone 14 Pro/15: Metal, 2048 context
  ///   ≥ 8 GB — iPhone 15 Pro/16 Pro/iPad Pro: Metal, 4096 context
  Future<OptimalSettings> getOptimalSettings() async {
    if (!Platform.isIOS) {
      return const OptimalSettings(
        computeBackend: 'auto', gpuLayers: 0, contextSize: 4096, cpuThreads: 4);
    }

    final caps = await FlutterLlama.instance.getDeviceCapabilities();
    final ramGB = caps.totalRamBytes / (1024 * 1024 * 1024);
    // Leave headroom for OS + model weights; use at most 6 CPU threads.
    final threads = caps.cpuCount.clamp(2, 6);

    if (ramGB < 3) {
      return OptimalSettings(
        computeBackend: 'cpu', gpuLayers: 0, contextSize: 512, cpuThreads: threads);
    } else if (ramGB < 4) {
      return OptimalSettings(
        computeBackend: 'metal', gpuLayers: 99, contextSize: 512, cpuThreads: threads);
    } else if (ramGB < 6) {
      return OptimalSettings(
        computeBackend: 'metal', gpuLayers: 99, contextSize: 1024, cpuThreads: threads);
    } else if (ramGB < 8) {
      return OptimalSettings(
        computeBackend: 'metal', gpuLayers: 99, contextSize: 2048, cpuThreads: threads);
    } else {
      return OptimalSettings(
        computeBackend: 'metal', gpuLayers: 99, contextSize: 4096, cpuThreads: threads);
    }
  }
}
