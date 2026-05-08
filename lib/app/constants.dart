import 'package:hugeicons/hugeicons.dart';

const kMaintenanceMode = false;

class CuratedModel {
  final String name;
  final String hfRepoId;
  final String tagline;
  final String approxSize;
  final int approxSizeBytes;
  final List<List<dynamic>> icon;
  final int iconColor;

  const CuratedModel({
    required this.name,
    required this.hfRepoId,
    required this.tagline,
    required this.approxSize,
    required this.approxSizeBytes,
    required this.icon,
    required this.iconColor,
  });
}

const curatedModels = [
  CuratedModel(
    name: 'Gemma 2 2B',
    hfRepoId: 'bartowski/gemma-2-2b-it-GGUF',
    tagline: 'Balanced reasoning',
    approxSize: '~1.6 GB',
    approxSizeBytes: 1717986918,
    icon: HugeIcons.strokeRoundedBrain,
    iconColor: 0xFF4F8EF7,
  ),
  CuratedModel(
    name: 'Gemmasutra Mini 2B',
    hfRepoId: 'bartowski/Gemmasutra-Mini-2B-v1-GGUF',
    tagline: 'Creative writing',
    approxSize: '~1.4 GB',
    approxSizeBytes: 1503238553,
    icon: HugeIcons.strokeRoundedFeather,
    iconColor: 0xFFE45C8A,
  ),
  CuratedModel(
    name: 'Phi-3.5 Mini',
    hfRepoId: 'bartowski/Phi-3.5-mini-instruct-GGUF',
    tagline: 'Code & reasoning',
    approxSize: '~2.2 GB',
    approxSizeBytes: 2362232012,
    icon: HugeIcons.strokeRoundedComputerTerminal01,
    iconColor: 0xFF29B6A8,
  ),
  CuratedModel(
    name: 'Qwen 2.5 1.5B',
    hfRepoId: 'bartowski/Qwen2.5-1.5B-Instruct-GGUF',
    tagline: 'Fast & efficient',
    approxSize: '~1.0 GB',
    approxSizeBytes: 1073741824,
    icon: HugeIcons.strokeRoundedFlash,
    iconColor: 0xFFF5A623,
  ),
  CuratedModel(
    name: 'Qwen 2.5 3B',
    hfRepoId: 'bartowski/Qwen2.5-3B-Instruct-GGUF',
    tagline: 'Strong multilingual',
    approxSize: '~1.9 GB',
    approxSizeBytes: 2040109465,
    icon: HugeIcons.strokeRoundedEarth,
    iconColor: 0xFF3FA96A,
  ),
  CuratedModel(
    name: 'Llama 3.2 1B',
    hfRepoId: 'bartowski/Llama-3.2-1B-Instruct-GGUF',
    tagline: 'Ultra lightweight',
    approxSize: '~0.8 GB',
    approxSizeBytes: 858993459,
    icon: HugeIcons.strokeRoundedAiChip,
    iconColor: 0xFF8B6FE8,
  ),
  CuratedModel(
    name: 'SmolLM2 1.7B',
    hfRepoId: 'bartowski/SmolLM2-1.7B-Instruct-GGUF',
    tagline: 'Offline speed',
    approxSize: '~1.1 GB',
    approxSizeBytes: 1181116006,
    icon: HugeIcons.strokeRoundedDashboardSpeed01,
    iconColor: 0xFFE0763A,
  ),
  CuratedModel(
    name: 'SmolVLM2 500M',
    hfRepoId: 'ggml-org/SmolVLM2-500M-Video-Instruct-GGUF',
    tagline: 'Vision language',
    approxSize: '~0.5 GB',
    approxSizeBytes: 536870912,
    icon: HugeIcons.strokeRoundedAiVisionRecognition,
    iconColor: 0xFF4AADCF,
  ),
];

const kCacheTypeOptions = ['F16', 'F32', 'Q8_0', 'Q5_1', 'Q5_0', 'Q4_1', 'Q4_0', 'IQ4_NL'];

const kSupportedLocales = [
  ('English', 'en'),
  ('Spanish', 'es'),
  ('French', 'fr'),
  ('German', 'de'),
  ('Japanese', 'ja'),
  ('Korean', 'ko'),
  ('Chinese', 'zh'),
  ('Arabic', 'ar'),
  ('Portuguese', 'pt'),
  ('Italian', 'it'),
];
