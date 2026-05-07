import 'dart:convert';
import 'package:device_calendar/device_calendar.dart';
import 'package:dio/dio.dart';
import 'package:disk_space/disk_space.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

class ToolCall {
  final String name;
  final Map<String, dynamic> params;
  const ToolCall({required this.name, required this.params});

  factory ToolCall.fromJson(Map<String, dynamic> j) => ToolCall(
        name: j['name'] as String,
        params: (j['params'] as Map<String, dynamic>?) ?? {},
      );
}

class MobileToolsService {
  MobileToolsService._();

  static final _calendarPlugin = DeviceCalendarPlugin();

  // Single Dio with mobile browser UA; individual calls override timeouts as needed.
  static final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 12),
    headers: {
      'User-Agent':
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile Safari/604.1',
      'Accept-Language': 'en-US,en;q=0.9',
    },
  ));

  // ── In-memory caches ──────────────────────────────────────────────────────────

  static List<Contact>? _contactCache;
  static DateTime? _contactCacheAt;
  static const _contactCacheTtl = Duration(minutes: 5);

  static List<Calendar>? _calendarCache;
  static DateTime? _calendarCacheAt;
  static const _calendarCacheTtl = Duration(seconds: 60);

  // Cached permission statuses — checked once per tool invocation, not every call.
  static final _permCache = <Permission, PermissionStatus>{};
  static DateTime? _permCacheAt;
  static const _permCacheTtl = Duration(seconds: 30);

  // ── Entry points ──────────────────────────────────────────────────────────────

  static ToolCall? parse(String text) {
    final s = text.indexOf('<tool_call>');
    final e = text.indexOf('</tool_call>');
    if (s == -1 || e == -1 || e <= s) return null;
    try {
      final raw = text.substring(s + 11, e).trim();
      final json = jsonDecode(raw) as Map<String, dynamic>;
      // Primary format: {"name": "...", "params": {...}}
      final name = (json['name'] ?? json['tool'] ?? json['function']) as String?;
      if (name == null || name.isEmpty) return null;
      final params = (json['params'] ??
              json['parameters'] ??
              json['arguments'] ??
              json['args'] ??
              <String, dynamic>{}) as Map<String, dynamic>?;
      return ToolCall(name: name, params: params ?? {});
    } catch (_) {
      return null;
    }
  }

  static Future<String> execute(ToolCall call) async {
    try {
      return switch (call.name) {
        // Device
        'get_datetime'           => Future.value(_getDatetime()),
        'get_battery'            => Future.value('Battery info unavailable.'),
        'get_storage_info'       => _getStorageInfo(),
        'get_clipboard'          => _getClipboard(),
        'set_clipboard'          => _setClipboard(call.params),
        // Calendar & reminders
        'get_calendar_events'    => _getCalendarEvents(call.params),
        'create_calendar_event'  => _createCalendarEvent(call.params),
        'get_reminders'          => _getReminders(call.params),
        'create_reminder'        => _createReminder(call.params),
        // Contacts
        'search_contacts'        => _searchContacts(call.params['query'] as String? ?? ''),
        'get_contact_details'    => _getContactDetails(call.params['name'] as String? ?? ''),
        // Web
        'web_search'             => _webSearch(call.params),
        'fetch_webpage'          => _fetchWebpage(call.params),
        'open_url'               => _openUrl(call.params),
        // Weather
        'get_weather'            => _getWeather(call.params),
        _                        => Future.value('Unknown tool: ${call.name}'),
      };
    } catch (e) {
      return 'Tool error: $e';
    }
  }

  // ── Permission helpers ────────────────────────────────────────────────────────

  // Returns true if the permission is granted. Caches the result briefly so
  // rapid consecutive tool calls don't spam iOS permission dialogs.
  static Future<bool> _perm(Permission p) async {
    final now = DateTime.now();
    if (_permCacheAt == null || now.difference(_permCacheAt!) > _permCacheTtl) {
      _permCache.clear();
      _permCacheAt = now;
    }
    var status = _permCache[p];
    if (status == null) {
      status = await p.request();
      _permCache[p] = status;
    }
    return status.isGranted;
  }

  // ── Calendar cache ────────────────────────────────────────────────────────────

  static Future<List<Calendar>> _getCalendars() async {
    final now = DateTime.now();
    if (_calendarCache != null &&
        _calendarCacheAt != null &&
        now.difference(_calendarCacheAt!) < _calendarCacheTtl) {
      return _calendarCache!;
    }
    final r = await _calendarPlugin.retrieveCalendars();
    _calendarCache = r.data?.toList() ?? [];
    _calendarCacheAt = now;
    return _calendarCache!;
  }

  // ── Contact cache ─────────────────────────────────────────────────────────────

  static Future<List<Contact>> _getContacts() async {
    final now = DateTime.now();
    if (_contactCache != null &&
        _contactCacheAt != null &&
        now.difference(_contactCacheAt!) < _contactCacheTtl) {
      return _contactCache!;
    }
    _contactCache = await FlutterContacts.getContacts(withProperties: true);
    _contactCacheAt = now;
    return _contactCache!;
  }

  // ── Network retry ─────────────────────────────────────────────────────────────

  // Retries a network call up to [tries] times with exponential back-off.
  // Stops early on client errors (4xx) since retrying won't help.
  static Future<T> _fetch<T>(Future<T> Function() fn, {int tries = 3}) async {
    for (var i = 0; i < tries; i++) {
      try {
        return await fn();
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code != null && code >= 400 && code < 500) rethrow; // don't retry 4xx
        if (i == tries - 1) rethrow;
        await Future.delayed(Duration(milliseconds: 600 * (i + 1)));
      }
    }
    throw Exception('All retry attempts failed');
  }

  // ── Datetime ──────────────────────────────────────────────────────────────────

  static String _getDatetime() {
    final now = DateTime.now();
    const weekdays = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday',
      'Friday', 'Saturday', 'Sunday',
    ];
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];
    final h   = now.hour.toString().padLeft(2, '0');
    final m   = now.minute.toString().padLeft(2, '0');
    final off = now.timeZoneOffset;
    final sgn = off.isNegative ? '-' : '+';
    final oh  = off.inHours.abs().toString().padLeft(2, '0');
    final om  = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '${weekdays[now.weekday - 1]}, ${months[now.month - 1]} ${now.day}, '
        '${now.year} at $h:$m (UTC$sgn$oh:$om ${now.timeZoneName})';
  }

  // ── Storage ───────────────────────────────────────────────────────────────────

  static Future<String> _getStorageInfo() async {
    final freeMb  = await DiskSpace.getFreeDiskSpace;
    final totalMb = await DiskSpace.getTotalDiskSpace;
    if (freeMb == null || totalMb == null) return 'Storage info unavailable.';
    final freeGb  = freeMb  / 1024;
    final totalGb = totalMb / 1024;
    final usedGb  = totalGb - freeGb;
    final pct     = (usedGb / totalGb * 100).round();
    return 'Storage: ${usedGb.toStringAsFixed(1)} GB used of '
        '${totalGb.toStringAsFixed(1)} GB ($pct%) — '
        '${freeGb.toStringAsFixed(1)} GB free';
  }

  // ── Clipboard ─────────────────────────────────────────────────────────────────

  static Future<String> _getClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) return 'Clipboard is empty.';
    final preview = text.length > 500 ? '${text.substring(0, 500)}…' : text;
    return 'Clipboard:\n$preview';
  }

  static Future<String> _setClipboard(Map<String, dynamic> p) async {
    final text = p['text'] as String? ?? '';
    if (text.isEmpty) return 'No text provided to copy.';
    await Clipboard.setData(ClipboardData(text: text));
    return 'Copied to clipboard.';
  }

  // ── Calendar ──────────────────────────────────────────────────────────────────

  static Future<String> _getCalendarEvents(Map<String, dynamic> p) async {
    if (!await _perm(Permission.calendarFullAccess)) {
      return 'Calendar permission denied. Go to Settings > Privacy to enable it.';
    }

    final dateStr = p['date'] as String? ?? '';
    final days    = ((p['days'] as num?)?.toInt() ?? 1).clamp(1, 14);

    DateTime date;
    try {
      date = dateStr.isEmpty ? DateTime.now() : DateTime.parse(dateStr);
    } catch (_) {
      date = DateTime.now();
    }

    final rangeStart = DateTime(date.year, date.month, date.day);
    final rangeEnd   = rangeStart.add(Duration(days: days));

    final cals = (await _getCalendars())
        .where((c) => !(c.accountType ?? '').toLowerCase().contains('reminder'))
        .toList();

    if (cals.isEmpty) return 'No calendars found.';

    // Fetch all calendars in parallel
    final futures = cals.map((cal) => _calendarPlugin.retrieveEvents(
          cal.id!,
          RetrieveEventsParams(startDate: rangeStart, endDate: rangeEnd),
        ));
    final results = await Future.wait(futures);

    final events = <Event>[];
    for (final r in results) {
      if (r.data != null) events.addAll(r.data!.whereType<Event>());
    }

    if (events.isEmpty) {
      return days == 1
          ? 'No events on ${_fmtDate(date)}.'
          : 'No events from ${_fmtDate(rangeStart)} to '
              '${_fmtDate(rangeEnd.subtract(const Duration(days: 1)))}.';
    }

    events.sort((a, b) => (a.start?.millisecondsSinceEpoch ?? 0)
        .compareTo(b.start?.millisecondsSinceEpoch ?? 0));

    final label = days == 1
        ? 'Events on ${_fmtDate(date)}'
        : 'Events ${_fmtDate(rangeStart)} — '
            '${_fmtDate(rangeEnd.subtract(const Duration(days: 1)))}';

    final buf = StringBuffer('$label:\n');
    for (final e in events) {
      if (e.allDay == true) {
        final dl = days > 1 && e.start != null
            ? ' (${_fmtDate(e.start!.toLocal())})'
            : '';
        buf.writeln('- All day$dl: ${e.title ?? "(no title)"}');
      } else if (e.start != null) {
        final s   = e.start!.toLocal();
        final t   = _fmtTime(s);
        final dp  = days > 1 ? '${_fmtDate(s)} ' : '';
        final loc = e.location?.isNotEmpty == true ? ' @ ${e.location}' : '';
        buf.writeln('- $dp$t: ${e.title ?? "(no title)"}$loc');
      }
    }
    return buf.toString().trim();
  }

  static Future<String> _createCalendarEvent(Map<String, dynamic> p) async {
    if (!await _perm(Permission.calendarFullAccess)) {
      return 'Calendar permission denied. Go to Settings > Privacy to enable it.';
    }

    final cals = await _getCalendars();
    if (cals.isEmpty) return 'No calendars found.';
    final cal = cals.firstWhere(
      (c) =>
          !(c.isReadOnly ?? false) &&
          !(c.accountType ?? '').toLowerCase().contains('reminder'),
      orElse: () => cals.first,
    );

    DateTime start, end;
    try {
      start = DateTime.parse(p['start'] as String? ?? '');
      end   = DateTime.parse(p['end']   as String? ?? '');
    } catch (_) {
      return 'Invalid date format. Use YYYY-MM-DDTHH:MM (e.g. 2026-05-01T14:30).';
    }

    if (end.isBefore(start)) {
      return 'End time must be after start time.';
    }

    final event = Event(
      cal.id!,
      title:       p['title']    as String? ?? 'New Event',
      description: p['notes']    as String?,
      location:    p['location'] as String?,
      start:       TZDateTime.from(start, local),
      end:         TZDateTime.from(end, local),
    );

    final result = await _calendarPlugin.createOrUpdateEvent(event);
    if (result?.isSuccess == true) {
      final loc = event.location?.isNotEmpty == true ? ' at ${event.location}' : '';
      return '"${event.title}" added to calendar: ${_fmtDatetime(start)}$loc.';
    }
    final errs = result?.errors.map((e) => e.errorMessage).join(', ') ?? '';
    return 'Failed to create event${errs.isNotEmpty ? ': $errs' : ''}.';
  }

  // ── Reminders ─────────────────────────────────────────────────────────────────

  static Future<String> _getReminders(Map<String, dynamic> p) async {
    if (!await _perm(Permission.reminders)) {
      return 'Reminders permission denied. Go to Settings > Privacy to enable it.';
    }

    final days = ((p['days'] as num?)?.toInt() ?? 7).clamp(1, 30);
    final now  = DateTime.now();
    final rs   = DateTime(now.year, now.month, now.day);
    final re   = rs.add(Duration(days: days));

    final reminderCals = (await _getCalendars())
        .where((c) => (c.accountType ?? '').toLowerCase().contains('reminder'))
        .toList();
    if (reminderCals.isEmpty) return 'No reminder lists found.';

    final futures = reminderCals.map((cal) => _calendarPlugin.retrieveEvents(
          cal.id!,
          RetrieveEventsParams(startDate: rs, endDate: re),
        ));
    final results = await Future.wait(futures);

    final reminders = <Event>[];
    for (final r in results) {
      if (r.data != null) reminders.addAll(r.data!.whereType<Event>());
    }

    if (reminders.isEmpty) return 'No reminders in the next $days days.';

    reminders.sort((a, b) => (a.start?.millisecondsSinceEpoch ?? 0)
        .compareTo(b.start?.millisecondsSinceEpoch ?? 0));

    final buf = StringBuffer('Upcoming reminders (next $days days):\n');
    for (final r in reminders) {
      final dt = r.start != null ? _fmtDatetime(r.start!.toLocal()) : 'No date';
      buf.writeln('- ${r.title ?? "(no title)"} — $dt');
    }
    return buf.toString().trim();
  }

  static Future<String> _createReminder(Map<String, dynamic> p) async {
    if (!await _perm(Permission.reminders)) {
      return 'Reminders permission denied. Go to Settings > Privacy to enable it.';
    }

    final reminderCals = (await _getCalendars())
        .where((c) =>
            !(c.isReadOnly ?? false) &&
            (c.accountType ?? '').toLowerCase().contains('reminder'))
        .toList();
    if (reminderCals.isEmpty) return 'No reminder list found.';

    DateTime due;
    try {
      due = DateTime.parse(p['due'] as String? ?? '');
    } catch (_) {
      due = DateTime.now().add(const Duration(hours: 1));
    }

    final event = Event(
      reminderCals.first.id!,
      title:       p['title'] as String? ?? 'Reminder',
      description: p['notes'] as String?,
      start: TZDateTime.from(due, local),
      end:   TZDateTime.from(due.add(const Duration(minutes: 15)), local),
    );

    final result = await _calendarPlugin.createOrUpdateEvent(event);
    return result?.isSuccess == true
        ? 'Reminder "${event.title}" set for ${_fmtDatetime(due)}.'
        : 'Failed to create reminder.';
  }

  // ── Contacts ──────────────────────────────────────────────────────────────────

  static Future<String> _searchContacts(String query) async {
    if (!await FlutterContacts.requestPermission(readonly: true)) {
      return 'Contacts permission denied. Go to Settings > Privacy to enable it.';
    }

    final all = await _getContacts();
    final q   = query.toLowerCase();
    final matches = query.isEmpty
        ? all
        : all.where((c) => c.displayName.toLowerCase().contains(q)).toList();

    if (matches.isEmpty) return 'No contacts found for "$query".';

    final buf = StringBuffer('Contacts matching "$query":\n');
    for (final c in matches.take(5)) {
      buf.write('- ${c.displayName}');
      if (c.phones.isNotEmpty) {
        buf.write(' | ${c.phones.map((p) => p.number).join(', ')}');
      }
      if (c.emails.isNotEmpty) {
        buf.write(' | ${c.emails.map((e) => e.address).join(', ')}');
      }
      buf.writeln();
    }
    if (matches.length > 5) {
      buf.writeln('(${matches.length - 5} more — be more specific)');
    }
    return buf.toString().trim();
  }

  static Future<String> _getContactDetails(String name) async {
    if (name.isEmpty) return 'Provide a contact name.';
    if (!await FlutterContacts.requestPermission(readonly: true)) {
      return 'Contacts permission denied. Go to Settings > Privacy to enable it.';
    }

    final all     = await _getContacts();
    final q       = name.toLowerCase();
    final matches = all.where((c) => c.displayName.toLowerCase().contains(q)).toList();

    if (matches.isEmpty) return 'No contact found for "$name".';

    final c   = matches.first;
    final buf = StringBuffer('${c.displayName}:\n');
    for (final p in c.phones) {
      buf.writeln('  ${p.label.name}: ${p.number}');
    }
    for (final e in c.emails) {
      buf.writeln('  ${e.label.name} email: ${e.address}');
    }
    if (c.addresses.isNotEmpty) {
      final a     = c.addresses.first;
      final parts = [a.street, a.city, a.state, a.postalCode, a.country]
          .where((s) => s.isNotEmpty);
      if (parts.isNotEmpty) buf.writeln('  Address: ${parts.join(', ')}');
    }
    for (final e in c.events) {
      if (e.label == EventLabel.birthday) {
        final yr = e.year != null ? '/${e.year}' : '';
        buf.writeln('  Birthday: ${e.month}/${e.day}$yr');
        break;
      }
    }
    if (c.notes.isNotEmpty && c.notes.first.note.isNotEmpty) {
      buf.writeln('  Notes: ${c.notes.first.note}');
    }
    if (matches.length > 1) {
      buf.writeln('(${matches.length - 1} other match(es) — be more specific if needed)');
    }
    return buf.toString().trim();
  }

  // ── Web search ────────────────────────────────────────────────────────────────

  // SearXNG public instances, tried in order until one succeeds.
  // These are open-source meta-search engines with no API key required.
  static const _searxInstances = [
    'https://searx.be',
    'https://search.inetol.net',
    'https://opnxng.com',
    'https://searxng.world',
  ];

  static Future<String> _webSearch(Map<String, dynamic> p) async {
    final query  = (p['query'] as String? ?? '').trim();
    final maxRes = ((p['max_results'] as num?)?.toInt() ?? 5).clamp(1, 10);
    if (query.isEmpty) return 'No search query provided.';

    // Try SearXNG instances — rich structured results, best option.
    for (final base in _searxInstances) {
      try {
        final resp = await _fetch(() => _dio.get<dynamic>(
              '$base/search',
              queryParameters: {
                'q': query,
                'format': 'json',
                'language': 'en',
                'safesearch': '1',
                'categories': 'general',
              },
              options: Options(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 8),
              ),
            ), tries: 1); // single attempt per instance — fall through quickly on failure

        final data    = resp.data;
        final results = (data is Map ? data['results'] : null) as List<dynamic>? ?? [];
        final answers = (data is Map ? data['answers'] : null) as List<dynamic>? ?? [];

        if (results.isEmpty && answers.isEmpty) continue;

        final buf = StringBuffer('Search results for "$query":\n\n');
        for (final a in answers) {
          buf.writeln('Answer: $a\n');
        }
        var count = 0;
        for (final item in results) {
          if (count >= maxRes) break;
          if (item is! Map) continue;
          final title   = (item['title']   as String? ?? '').trim();
          final snippet = (item['content'] as String? ?? '').trim();
          final url     = (item['url']     as String? ?? '').trim();
          if (title.isEmpty && snippet.isEmpty) continue;
          if (title.isNotEmpty) buf.writeln('**$title**');
          if (snippet.isNotEmpty) {
            buf.writeln(snippet.length > 300
                ? '${snippet.substring(0, 300)}…'
                : snippet);
          }
          if (url.isNotEmpty) buf.writeln(url);
          buf.writeln();
          count++;
        }
        if (count == 0) continue;
        return buf.toString().trim();
      } catch (_) {
        continue; // try next instance
      }
    }

    // Fallback: DuckDuckGo Instant Answer API — good for facts, dates, definitions.
    return _webSearchDdgFallback(query, maxRes);
  }

  static Future<String> _webSearchDdgFallback(String query, int maxRes) async {
    try {
      final resp = await _fetch(() => _dio.get<dynamic>(
            'https://api.duckduckgo.com/',
            queryParameters: {
              'q': query,
              'format': 'json',
              'no_html': '1',
              'skip_disambig': '1',
              't': 'bud_ai',
            },
            options: Options(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 10),
            ),
          ));

      final data     = resp.data is Map ? resp.data as Map<String, dynamic> : {};
      final answer   = (data['Answer']       as String? ?? '').trim();
      final abstract = (data['AbstractText'] as String? ?? '').trim();
      final srcName  = (data['AbstractSource'] as String? ?? '').trim();
      final srcUrl   = (data['AbstractURL']   as String? ?? '').trim();
      final topics   = (data['RelatedTopics'] as List<dynamic>? ?? []);

      if (answer.isEmpty && abstract.isEmpty && topics.isEmpty) {
        return 'No results found for "$query". '
            'Try fetch_webpage with a specific URL for more detailed information.';
      }

      final buf = StringBuffer('Results for "$query":\n\n');
      if (answer.isNotEmpty) buf.writeln('Answer: $answer\n');
      if (abstract.isNotEmpty) {
        final src = srcName.isNotEmpty ? ' ($srcName)' : '';
        buf.writeln('$abstract$src');
        if (srcUrl.isNotEmpty) buf.writeln(srcUrl);
        buf.writeln();
      }
      var count = 0;
      for (final t in topics) {
        if (count >= maxRes) break;
        if (t is! Map) continue;
        final text = (t['Text']     as String? ?? '').trim();
        final link = (t['FirstURL'] as String? ?? '').trim();
        if (text.isEmpty) continue;
        buf.writeln(text.length > 200 ? '${text.substring(0, 200)}…' : text);
        if (link.isNotEmpty) buf.writeln(link);
        buf.writeln();
        count++;
      }
      return buf.toString().trim();
    } catch (_) {
      return 'Web search unavailable (no internet connection).';
    }
  }

  // ── Fetch webpage ─────────────────────────────────────────────────────────────

  static Future<String> _fetchWebpage(Map<String, dynamic> p) async {
    final url     = (p['url'] as String? ?? '').trim();
    final maxChar = ((p['max_chars'] as num?)?.toInt() ?? 4000).clamp(500, 8000);
    if (url.isEmpty) return 'No URL provided.';

    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || !uri.scheme.startsWith('http')) {
      return 'Only http/https URLs are supported for fetch_webpage.';
    }

    // Primary: Jina AI Reader — converts any page to clean, readable markdown.
    // No API key required; generous free tier.
    try {
      final resp = await _fetch(() => _dio.get<String>(
            'https://r.jina.ai/$url',
            options: Options(
              responseType: ResponseType.plain,
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              headers: {'X-Return-Format': 'text'},
            ),
          ), tries: 2);
      final text = (resp.data ?? '').trim();
      if (text.length > 100) {
        final trunc = text.length > maxChar
            ? '${text.substring(0, maxChar)}\n\n[Truncated — ${text.length - maxChar} more chars]'
            : text;
        return 'Content from $url:\n\n$trunc';
      }
    } catch (_) {}

    // Fallback: direct fetch + HTML strip.
    try {
      final resp = await _fetch(() => _dio.get<String>(
            url,
            options: Options(
              responseType: ResponseType.plain,
              receiveTimeout: const Duration(seconds: 15),
            ),
          ), tries: 2);
      final text  = _stripHtml(resp.data ?? '');
      final trunc = text.length > maxChar
          ? '${text.substring(0, maxChar)}\n[Truncated]'
          : text;
      return 'Content from $url:\n\n$trunc';
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      return 'Failed to fetch $url${code != null ? ' (HTTP $code)' : ': ${e.message}'}.';
    }
  }

  // ── Open URL ──────────────────────────────────────────────────────────────────

  static Future<String> _openUrl(Map<String, dynamic> p) async {
    final url = (p['url'] as String? ?? '').trim();
    if (url.isEmpty) return 'No URL provided.';

    final uri = Uri.tryParse(url);
    if (uri == null) return 'Invalid URL: $url';

    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return 'Opened: $url';
    }
    return 'Cannot open: $url — make sure the URL format is correct.';
  }

  // ── Weather ───────────────────────────────────────────────────────────────────

  static Future<String> _getWeather(Map<String, dynamic> p) async {
    final location = (p['location'] as String? ?? '').trim();
    final loc      = location.isEmpty ? '' : Uri.encodeComponent(location);
    final url      = 'https://wttr.in/${loc.isEmpty ? "" : loc}?format=4';

    try {
      final resp = await _fetch(() => _dio.get<String>(
            url,
            options: Options(
              responseType: ResponseType.plain,
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 10),
            ),
          ), tries: 2);
      final text = (resp.data ?? '').trim();
      return text.isNotEmpty ? 'Weather: $text' : 'Weather data unavailable.';
    } catch (_) {
      return 'Weather unavailable (no internet or unknown location).';
    }
  }

  // ── HTML stripping ────────────────────────────────────────────────────────────

  static String _stripHtml(String html) {
    var t = html
        .replaceAll(
            RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false), ' ')
        .replaceAll(
            RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&mdash;', '-')
        .replaceAll('&ndash;', '-')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return t;
  }

  // ── Formatters ────────────────────────────────────────────────────────────────

  static String _fmtDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  static String _fmtTime(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  static String _fmtDatetime(DateTime d) => '${_fmtDate(d)} at ${_fmtTime(d)}';
}
