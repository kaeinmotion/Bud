import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class InferenceTuning {
  final double outputTokenScale;
  final int extraPromptReserveTokens;
  final int clearBeforeHeadroomBytes;
  final int clearAfterHeadroomBytes;
  final double clearBeforeContextFill;
  final double clearAfterContextFill;
  final bool preferKvReuse;

  const InferenceTuning({
    required this.outputTokenScale,
    required this.extraPromptReserveTokens,
    required this.clearBeforeHeadroomBytes,
    required this.clearAfterHeadroomBytes,
    required this.clearBeforeContextFill,
    required this.clearAfterContextFill,
    required this.preferKvReuse,
  });

  static const baseline = InferenceTuning(
    outputTokenScale: 1.0,
    extraPromptReserveTokens: 0,
    clearBeforeHeadroomBytes: 220 * 1024 * 1024,
    clearAfterHeadroomBytes: 260 * 1024 * 1024,
    clearBeforeContextFill: 0.72,
    clearAfterContextFill: 0.68,
    preferKvReuse: true,
  );
}

class InferenceRunRecord {
  final String modelKey;
  final int contextSize;
  final String backend;
  final int gpuLayers;
  final int promptTokens;
  final int responseTokens;
  final int requestedMaxTokens;
  final int timeToFirstTokenMs;
  final int totalMs;
  final double tokensPerSec;
  final int headroomBeforeBytes;
  final int headroomAfterBytes;
  final double contextFillBefore;
  final double contextFillAfter;
  final bool compactedPrompt;
  final bool memoryPressure;

  const InferenceRunRecord({
    required this.modelKey,
    required this.contextSize,
    required this.backend,
    required this.gpuLayers,
    required this.promptTokens,
    required this.responseTokens,
    required this.requestedMaxTokens,
    required this.timeToFirstTokenMs,
    required this.totalMs,
    required this.tokensPerSec,
    required this.headroomBeforeBytes,
    required this.headroomAfterBytes,
    required this.contextFillBefore,
    required this.contextFillAfter,
    required this.compactedPrompt,
    required this.memoryPressure,
  });
}

class InferenceProfileService {
  static const _key = 'bud_inference_profiles_v2';
  static const _alpha = 0.25;

  Future<InferenceTuning> tuningFor(String modelKey) async {
    final profile = await _loadProfile(modelKey);
    if (profile == null) return InferenceTuning.baseline;

    final runs = (profile['runs'] as num?)?.toInt() ?? 0;
    final pressure = (profile['memoryPressureRuns'] as num?)?.toInt() ?? 0;
    final pressureRate = runs == 0 ? 0.0 : pressure / runs;
    final avgHeadroom =
        (profile['avgHeadroomAfterBytes'] as num?)?.toDouble() ?? 0.0;
    final avgFill = (profile['avgContextFillAfter'] as num?)?.toDouble() ?? 0.0;
    final avgTps = (profile['avgTokensPerSec'] as num?)?.toDouble() ?? 0.0;

    var scale = 1.0;
    var extraReserve = 0;
    var preferKvReuse = true;
    var beforeHeadroom = InferenceTuning.baseline.clearBeforeHeadroomBytes;
    var afterHeadroom = InferenceTuning.baseline.clearAfterHeadroomBytes;
    var beforeFill = InferenceTuning.baseline.clearBeforeContextFill;
    var afterFill = InferenceTuning.baseline.clearAfterContextFill;

    if (pressureRate >= 0.15 ||
        (avgHeadroom > 0 && avgHeadroom < 220 * 1024 * 1024)) {
      scale = 0.70;
      extraReserve = 96;
      preferKvReuse = false;
      beforeHeadroom = 320 * 1024 * 1024;
      afterHeadroom = 360 * 1024 * 1024;
      beforeFill = 0.58;
      afterFill = 0.54;
    } else if (avgFill > 0.70) {
      scale = 0.85;
      extraReserve = 64;
      beforeFill = 0.64;
      afterFill = 0.60;
    } else if (runs >= 5 && avgTps > 12 && avgHeadroom > 700 * 1024 * 1024) {
      beforeHeadroom = 160 * 1024 * 1024;
      afterHeadroom = 190 * 1024 * 1024;
      beforeFill = 0.80;
      afterFill = 0.76;
    }

    return InferenceTuning(
      outputTokenScale: scale,
      extraPromptReserveTokens: extraReserve,
      clearBeforeHeadroomBytes: beforeHeadroom,
      clearAfterHeadroomBytes: afterHeadroom,
      clearBeforeContextFill: beforeFill,
      clearAfterContextFill: afterFill,
      preferKvReuse: preferKvReuse,
    );
  }

  Future<void> record(InferenceRunRecord record) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeAll(prefs.getString(_key));
    final old = (all[record.modelKey] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{};
    final runs = ((old['runs'] as num?)?.toInt() ?? 0) + 1;

    double ema(String key, double value) {
      final prev = (old[key] as num?)?.toDouble();
      if (prev == null || prev == 0) return value;
      return prev * (1 - _alpha) + value * _alpha;
    }

    all[record.modelKey] = <String, dynamic>{
      'runs': runs,
      'memoryPressureRuns':
          ((old['memoryPressureRuns'] as num?)?.toInt() ?? 0) +
              (record.memoryPressure ? 1 : 0),
      'compactedRuns': ((old['compactedRuns'] as num?)?.toInt() ?? 0) +
          (record.compactedPrompt ? 1 : 0),
      'avgPromptTokens': ema('avgPromptTokens', record.promptTokens.toDouble()),
      'avgResponseTokens':
          ema('avgResponseTokens', record.responseTokens.toDouble()),
      'avgTimeToFirstTokenMs':
          ema('avgTimeToFirstTokenMs', record.timeToFirstTokenMs.toDouble()),
      'avgTotalMs': ema('avgTotalMs', record.totalMs.toDouble()),
      'avgTokensPerSec': ema('avgTokensPerSec', record.tokensPerSec),
      'avgHeadroomBeforeBytes':
          ema('avgHeadroomBeforeBytes', record.headroomBeforeBytes.toDouble()),
      'avgHeadroomAfterBytes':
          ema('avgHeadroomAfterBytes', record.headroomAfterBytes.toDouble()),
      'avgContextFillBefore':
          ema('avgContextFillBefore', record.contextFillBefore),
      'avgContextFillAfter':
          ema('avgContextFillAfter', record.contextFillAfter),
      'lastContextSize': record.contextSize,
      'lastBackend': record.backend,
      'lastGpuLayers': record.gpuLayers,
      'updatedAt': DateTime.now().toIso8601String(),
    };

    await prefs.setString(_key, jsonEncode(all));
  }

  Future<void> recordBenchmark({
    required String modelKey,
    required int contextSize,
    required String backend,
    required int gpuLayers,
    required bool healthy,
    required int timeToFirstTokenMs,
    required int totalMs,
    required double tokensPerSec,
    required int headroomAfterBytes,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeAll(prefs.getString(_key));
    final old =
        (all[modelKey] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};

    all[modelKey] = <String, dynamic>{
      ...old,
      'benchmarkRuns': ((old['benchmarkRuns'] as num?)?.toInt() ?? 0) + 1,
      'benchmarkFailures': ((old['benchmarkFailures'] as num?)?.toInt() ?? 0) +
          (healthy ? 0 : 1),
      'lastBenchmarkHealthy': healthy,
      'lastBenchmarkTtftMs': timeToFirstTokenMs,
      'lastBenchmarkTotalMs': totalMs,
      'lastBenchmarkTokensPerSec': tokensPerSec,
      'lastBenchmarkHeadroomAfterBytes': headroomAfterBytes,
      'lastContextSize': contextSize,
      'lastBackend': backend,
      'lastGpuLayers': gpuLayers,
      'updatedAt': DateTime.now().toIso8601String(),
    };

    await prefs.setString(_key, jsonEncode(all));
  }

  Future<Map<String, dynamic>?> _loadProfile(String modelKey) async {
    final prefs = await SharedPreferences.getInstance();
    final all = _decodeAll(prefs.getString(_key));
    return (all[modelKey] as Map?)?.cast<String, dynamic>();
  }

  static Map<String, dynamic> _decodeAll(String? source) {
    if (source == null || source.isEmpty) return <String, dynamic>{};
    try {
      return (jsonDecode(source) as Map).cast<String, dynamic>();
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}
