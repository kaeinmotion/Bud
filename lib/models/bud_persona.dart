import 'package:flutter/material.dart';

class BudPersona {
  final String id;
  final String name;
  final List<List<dynamic>> icon;
  final String tagline;
  final String description;
  final String systemPrompt;
  final String category;
  final int accentColorValue;
  final double temperature;
  final int maxResponseTokens;

  const BudPersona({
    required this.id,
    required this.name,
    required this.icon,
    required this.tagline,
    required this.description,
    required this.systemPrompt,
    required this.category,
    required this.accentColorValue,
    this.temperature = 0.7,
    this.maxResponseTokens = 1024,
  });

  Color get accentColor => Color(accentColorValue);

  Map<String, dynamic> toJson() => {'id': id};

  static BudPersona? fromId(String id, List<BudPersona> catalog) =>
      catalog.where((b) => b.id == id).firstOrNull;
}
