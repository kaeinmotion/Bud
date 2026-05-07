import 'mobile_tools_service.dart';

// Pre-executes device tools based on user message keywords BEFORE the LLM runs.
// The LLM never needs to emit tool-call JSON for common reads — it just synthesizes
// the pre-fetched facts. Eliminates ReAct failures on small 1B models entirely.
class IntentPrefetcher {
  IntentPrefetcher._();

  static Future<String?> prefetch(String userMessage) async {
    final msg = userMessage.toLowerCase();
    final toolsToRun = <String>{};

    if (_has(msg, ['time', 'clock', 'hour', "o'clock", 'what time'])) {
      toolsToRun.add('get_datetime');
    }
    if (_has(msg, ['today', 'date', 'day', 'what day', 'weekday'])) {
      toolsToRun.add('get_datetime');
    }
    if (_has(msg, ['calendar', 'schedule', 'event', 'meeting', 'appointment', 'today', 'tomorrow', 'this week', 'next week'])) {
      toolsToRun.add('get_calendar_events');
    }
    if (_has(msg, ['weather', 'rain', 'temperature', 'sunny', 'forecast', 'hot outside', 'cold outside'])) {
      toolsToRun.add('get_weather');
    }
    if (_has(msg, ['battery', 'charge', 'charging', 'power'])) {
      toolsToRun.add('get_battery');
    }
    if (_has(msg, ['storage', 'disk space', 'free space', 'full', 'storage left'])) {
      toolsToRun.add('get_storage_info');
    }
    if (_has(msg, ['reminder', 'remind me', 'reminders', 'todo'])) {
      toolsToRun.add('get_reminders');
    }
    if (_has(msg, ['clipboard', 'copied', 'paste', 'what did i copy'])) {
      toolsToRun.add('get_clipboard');
    }

    // Contact lookup — extract name from message
    String? contactQuery;
    if (_has(msg, ['contact', 'phone number', 'phone of', 'number of', 'email of', 'reach', 'call ', 'text '])) {
      contactQuery = _extractName(msg);
      if (contactQuery != null) toolsToRun.add('search_contacts');
    }

    if (toolsToRun.isEmpty) return null;

    // Fan out all tool calls in parallel — results arrive before LLM even starts.
    final futures = toolsToRun.map((tool) => _run(tool, msg, contactQuery)
        .then((result) => '• $result')
        .catchError((_) => '• [$tool: unavailable]'));

    final results = await Future.wait(futures);
    return '[LIVE DEVICE DATA — use these facts to answer]:\n${results.join('\n')}';
  }

  static bool _has(String msg, List<String> keywords) =>
      keywords.any(msg.contains);

  static Future<String> _run(String tool, String msg, String? contactQuery) {
    final call = switch (tool) {
      'get_datetime' => const ToolCall(name: 'get_datetime', params: {}),
      'get_calendar_events' => ToolCall(name: 'get_calendar_events', params: {
        'date': DateTime.now().toIso8601String().substring(0, 10),
        'days': msg.contains('week') ? 7 : msg.contains('tomorrow') ? 2 : 1,
      }),
      'get_weather' => const ToolCall(name: 'get_weather', params: {}),
      'get_battery' => const ToolCall(name: 'get_battery', params: {}),
      'get_storage_info' => const ToolCall(name: 'get_storage_info', params: {}),
      'get_reminders' => const ToolCall(name: 'get_reminders', params: {'days': 7}),
      'get_clipboard' => const ToolCall(name: 'get_clipboard', params: {}),
      'search_contacts' => ToolCall(name: 'search_contacts', params: {'query': contactQuery ?? ''}),
      _ => ToolCall(name: tool, params: {}),
    };
    return MobileToolsService.execute(call).timeout(const Duration(seconds: 10));
  }

  // Extracts a person name from the user message after trigger words.
  static String? _extractName(String msg) {
    final pattern = RegExp(
      r'(?:call|text|email|contact|number of|phone of|phone for|email of|reach)\s+([a-z][a-z]+(?:\s+[a-z]+)?)',
      caseSensitive: false,
    );
    final match = pattern.firstMatch(msg);
    return match?.group(1)?.trim();
  }
}
