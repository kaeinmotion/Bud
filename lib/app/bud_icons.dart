import 'package:hugeicons/hugeicons.dart';

// Maps the icon_key strings stored in Supabase/local JSON to HugeIcon vector data.
// Add new entries here whenever a new icon key is introduced in the DB.
const budIconMap = <String, List<List<dynamic>>>{
  // Productivity
  'edit01': HugeIcons.strokeRoundedEdit01,
  'analytics01': HugeIcons.strokeRoundedAnalytics01,
  'briefcase01': HugeIcons.strokeRoundedBriefcase01,
  // Technical
  'code': HugeIcons.strokeRoundedCode,
  'serverStack01': HugeIcons.strokeRoundedServerStack01,
  // Education
  'book01': HugeIcons.strokeRoundedBook01,
  'calculator': HugeIcons.strokeRoundedCalculator,
  'chatTranslate': HugeIcons.strokeRoundedChatTranslate,
  // Lifestyle
  'chef': HugeIcons.strokeRoundedChef,
  'dumbbell01': HugeIcons.strokeRoundedDumbbell01,
  'health': HugeIcons.strokeRoundedHealth,
  'airplane01': HugeIcons.strokeRoundedAirplane01,
  // Healthcare / Nursing
  'hospitalBed01': HugeIcons.strokeRoundedHospitalBed01,
  'baby01': HugeIcons.strokeRoundedBaby01,
  'firstAidKit': HugeIcons.strokeRoundedFirstAidKit,
  'microscope': HugeIcons.strokeRoundedMicroscope,
  'brain': HugeIcons.strokeRoundedBrain,
  'babyBottle': HugeIcons.strokeRoundedBabyBottle,
  'clinic': HugeIcons.strokeRoundedClinic,
  'medicine01': HugeIcons.strokeRoundedMedicine01,
  'doctor01': HugeIcons.strokeRoundedDoctor01,
  'injection': HugeIcons.strokeRoundedInjection,
  'bloodPressure': HugeIcons.strokeRoundedBloodPressure,
  'dna': HugeIcons.strokeRoundedDna,
  'hospital01': HugeIcons.strokeRoundedHospital01,
  'bandage': HugeIcons.strokeRoundedBandage,
};

List<List<dynamic>> iconFromKey(String key) =>
    budIconMap[key] ?? HugeIcons.strokeRoundedDoctor01;
