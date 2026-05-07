/// Параметры для генерации текста
class GenerationParams {
  /// Температура для сэмплинга (0.0 - 2.0, default: 0.8)
  final double temperature;

  /// Top-P сэмплинг (0.0 - 1.0, default: 0.95)
  final double topP;

  /// Top-K сэмплинг (default: 40)
  final int topK;

  /// Максимальное количество токенов для генерации
  final int maxTokens;

  /// Repeat penalty для предотвращения повторов
  final double repeatPenalty;

  /// Min-P sampling threshold (0.0–1.0, default: 0.05).
  /// Filters tokens whose probability < min_p * max_token_probability.
  final double minP;

  /// Промпт для генерации
  final String prompt;

  /// Stop sequences - строки, при которых генерация останавливается
  final List<String> stopSequences;

  /// Mirostat v2: surprise-based sampling for stable long-form output.
  /// When true, [mirostatTau] and [mirostatEta] control target entropy and
  /// learning rate respectively. top_k/top_p are ignored when this is active.
  final bool useMirostat;

  /// Mirostat v2 target entropy (typical: 5.0).
  final double mirostatTau;

  /// Mirostat v2 learning rate (typical: 0.1).
  final double mirostatEta;

  /// Dynamic temperature: entropy-based ±[dynatempRange] around base [temperature].
  /// When true, the sampler adapts temperature per token based on logit entropy.
  final bool useDynatemp;

  /// Half-range for dynamic temperature (typical: 0.5 → temp varies ±0.5).
  final double dynatempRange;

  const GenerationParams({
    required this.prompt,
    this.temperature = 0.8,
    this.topP = 0.95,
    this.topK = 40,
    this.maxTokens = 512,
    this.repeatPenalty = 1.1,
    this.minP = 0.05,
    this.stopSequences = const [],
    this.useMirostat = false,
    this.mirostatTau = 5.0,
    this.mirostatEta = 0.1,
    this.useDynatemp = false,
    this.dynatempRange = 0.5,
  });

  Map<String, dynamic> toMap() {
    return {
      'prompt': prompt,
      'temperature': temperature,
      'topP': topP,
      'topK': topK,
      'maxTokens': maxTokens,
      'repeatPenalty': repeatPenalty,
      'minP': minP,
      'stopSequences': stopSequences,
      'useMirostat': useMirostat,
      'mirostatTau': mirostatTau,
      'mirostatEta': mirostatEta,
      'useDynatemp': useDynatemp,
      'dynatempRange': dynatempRange,
    };
  }

  @override
  String toString() {
    return 'GenerationParams(temperature: $temperature, topP: $topP, '
        'topK: $topK, maxTokens: $maxTokens, repeatPenalty: $repeatPenalty, '
        'minP: $minP, useMirostat: $useMirostat, useDynatemp: $useDynatemp, '
        'prompt length: ${prompt.length}, stopSequences: $stopSequences)';
  }
}





