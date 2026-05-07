import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import '../models/bud_skill.dart';

class SkillService {
  SkillService._();

  static final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 12),
  ));

  // ── Storage ───────────────────────────────────────────────────────────────────

  static Future<File> _file(String budId) async {
    final dir = await getApplicationSupportDirectory();
    final folder = Directory('${dir.path}/bud_skills');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    return File('${folder.path}/$budId.json');
  }

  static Future<List<BudSkill>> loadSkills(String budId) async {
    try {
      final f = await _file(budId);
      if (!f.existsSync()) return [];
      final raw = await f.readAsString();
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => BudSkill.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveSkills(String budId, List<BudSkill> skills) async {
    final f = await _file(budId);
    await f.writeAsString(jsonEncode(skills.map((s) => s.toJson()).toList()));
  }

  static Future<void> addOrUpdateSkill(String budId, BudSkill skill) async {
    final skills = await loadSkills(budId);
    final idx = skills.indexWhere((s) => s.id == skill.id);
    if (idx == -1) {
      skills.add(skill);
    } else {
      skills[idx] = skill;
    }
    await saveSkills(budId, skills);
  }

  static Future<void> deleteSkill(String budId, String skillId) async {
    final skills = await loadSkills(budId);
    skills.removeWhere((s) => s.id == skillId);
    await saveSkills(budId, skills);
  }

  // ── Execution ─────────────────────────────────────────────────────────────────

  // Executes a skill by its toolName. Returns the response text.
  static Future<String?> execute(
      List<BudSkill> skills, String toolName, Map<String, dynamic> params) async {
    final skill = skills.where((s) => s.toolName == toolName).firstOrNull;
    if (skill == null) return null;

    // Substitute {param} placeholders in URL
    var url = skill.url;
    for (final entry in params.entries) {
      url = url.replaceAll('{${entry.key}}', Uri.encodeComponent('${entry.value}'));
    }

    try {
      final Response<dynamic> resp;
      if (skill.method == 'POST') {
        resp = await _dio.post<dynamic>(url, data: params);
      } else {
        final queryParams = <String, dynamic>{};
        for (final entry in params.entries) {
          if (!url.contains('{${entry.key}}')) queryParams[entry.key] = entry.value;
        }
        resp = await _dio.get<dynamic>(url,
            queryParameters: queryParams.isEmpty ? null : queryParams);
      }

      final data = resp.data;
      if (data is String) return data.length > 1000 ? '${data.substring(0, 1000)}…' : data;
      final text = const JsonEncoder.withIndent('  ').convert(data);
      return text.length > 1000 ? '${text.substring(0, 1000)}…' : text;
    } on DioException catch (e) {
      return 'Skill error (HTTP ${e.response?.statusCode ?? 'no response'}): ${e.message}';
    } catch (e) {
      return 'Skill error: $e';
    }
  }

  // Builds the skill definitions block to inject into the system prompt.
  static String buildSystemPromptBlock(List<BudSkill> skills) {
    if (skills.isEmpty) return '';
    final buf = StringBuffer('\nCUSTOM SKILLS (user-defined tools):\n');
    for (final s in skills) {
      buf.write('${s.toolName} — ${s.description}');
      if (s.paramHints?.isNotEmpty == true) {
        buf.write(' | params: ${s.paramHints}');
      }
      buf.writeln();
    }
    buf.writeln('Call them with: <tool_call>{"name":"SKILL_NAME","params":{"key":"value"}}</tool_call>');
    return buf.toString();
  }
}
