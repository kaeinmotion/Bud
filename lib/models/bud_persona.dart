import 'package:flutter/material.dart';
import '../app/bud_icons.dart';

class BudPersona {
  final String id;
  final String name;
  final List<List<dynamic>> icon;
  final String iconKey;
  final String tagline;
  final String description;
  final String systemPrompt;
  final String category;
  final int accentColorValue;
  final double temperature;
  final int maxResponseTokens;
  // null = catalog bud (Supabase-only); non-null = created on this device
  final String? publisherId;

  const BudPersona({
    required this.id,
    required this.name,
    required this.icon,
    required this.iconKey,
    required this.tagline,
    required this.description,
    required this.systemPrompt,
    required this.category,
    required this.accentColorValue,
    this.temperature = 0.7,
    this.maxResponseTokens = 1024,
    this.publisherId,
  });

  Color get accentColor => Color(accentColorValue);

  // Full serialization — used when saving installed buds locally for offline use.
  Map<String, dynamic> toLocalJson() => {
    'id': id,
    'name': name,
    'iconKey': iconKey,
    'tagline': tagline,
    'description': description,
    'systemPrompt': systemPrompt,
    'category': category,
    'accentColorValue': accentColorValue,
    'temperature': temperature,
    'maxResponseTokens': maxResponseTokens,
    if (publisherId != null) 'publisherId': publisherId,
  };

  // Deserialize from local JSON (installed_buds.json) or Supabase row.
  // Supabase uses snake_case; local JSON uses camelCase — supports both.
  factory BudPersona.fromJson(Map<String, dynamic> j) {
    final key = (j['iconKey'] ?? j['icon_key'] ?? 'doctor01') as String;
    return BudPersona(
      id: j['id'] as String,
      name: j['name'] as String,
      iconKey: key,
      icon: iconFromKey(key),
      tagline: j['tagline'] as String,
      description: j['description'] as String,
      systemPrompt: (j['systemPrompt'] ?? j['system_prompt']) as String,
      category: j['category'] as String,
      accentColorValue:
          (j['accentColorValue'] ?? j['accent_color_value']) as int,
      temperature: (j['temperature'] as num? ?? 0.7).toDouble(),
      maxResponseTokens:
          (j['maxResponseTokens'] ?? j['max_response_tokens']) as int? ?? 1024,
      publisherId: j['publisherId'] as String?,
    );
  }

  BudPersona copyWith({
    String? id,
    String? name,
    List<List<dynamic>>? icon,
    String? iconKey,
    String? tagline,
    String? description,
    String? systemPrompt,
    String? category,
    int? accentColorValue,
    double? temperature,
    int? maxResponseTokens,
    String? publisherId,
  }) => BudPersona(
    id: id ?? this.id,
    name: name ?? this.name,
    icon: icon ?? this.icon,
    iconKey: iconKey ?? this.iconKey,
    tagline: tagline ?? this.tagline,
    description: description ?? this.description,
    systemPrompt: systemPrompt ?? this.systemPrompt,
    category: category ?? this.category,
    accentColorValue: accentColorValue ?? this.accentColorValue,
    temperature: temperature ?? this.temperature,
    maxResponseTokens: maxResponseTokens ?? this.maxResponseTokens,
    publisherId: publisherId ?? this.publisherId,
  );

  static BudPersona? fromId(String id, List<BudPersona> catalog) =>
      catalog.where((b) => b.id == id).firstOrNull;
}
