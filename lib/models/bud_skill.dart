class BudSkill {
  final String id;
  final String name;         // display: "Weather Checker"
  final String toolName;     // snake_case for LLM: "check_weather"
  final String description;  // LLM sees this to know when/how to use the skill
  final String method;       // GET or POST
  final String url;          // URL with optional {param} placeholders
  final String? paramHints;  // e.g. "city: city name, units: metric or imperial"

  const BudSkill({
    required this.id,
    required this.name,
    required this.toolName,
    required this.description,
    required this.method,
    required this.url,
    this.paramHints,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'toolName': toolName,
    'description': description,
    'method': method,
    'url': url,
    if (paramHints != null) 'paramHints': paramHints,
  };

  factory BudSkill.fromJson(Map<String, dynamic> j) => BudSkill(
    id: j['id'] as String,
    name: j['name'] as String,
    toolName: j['toolName'] as String,
    description: j['description'] as String,
    method: j['method'] as String? ?? 'GET',
    url: j['url'] as String,
    paramHints: j['paramHints'] as String?,
  );

  BudSkill copyWith({
    String? name,
    String? toolName,
    String? description,
    String? method,
    String? url,
    String? paramHints,
  }) => BudSkill(
    id: id,
    name: name ?? this.name,
    toolName: toolName ?? this.toolName,
    description: description ?? this.description,
    method: method ?? this.method,
    url: url ?? this.url,
    paramHints: paramHints ?? this.paramHints,
  );
}
