import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:quick_actions/quick_actions.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'app/colors.dart';
import 'app/theme.dart';
import 'app/constants.dart';
import 'app/supabase_config.dart';
import 'services/bud_storage.dart';
import 'services/llm_service.dart';
import 'services/lifecycle_observer.dart';
import 'state/models_state.dart';
import 'state/chat_state.dart';
import 'state/settings_state.dart';
import 'state/buds_state.dart';
import 'screens/chat_screen.dart';
import 'screens/terms_screen.dart';
import 'screens/maintenance_screen.dart';

void _writeCrashLog(String message) {
  try {
    // Use temp dir which is always writable on iOS sandbox
    final file = File('${Directory.systemTemp.path}/bud_crash.txt');
    file.writeAsStringSync(
      '${DateTime.now().toIso8601String()}: $message\n',
      mode: FileMode.append,
    );
    // ignore: avoid_print
    print('[BUD_CRASH] $message');
  } catch (e) {
    // ignore: avoid_print
    print('[BUD_CRASH_WRITE_FAILED] $e -- original: $message');
  }
}

// Call runApp immediately — no awaits in main so the UI renders right away.
// All async startup work happens inside _BudsAppState._asyncInit().
void main() {
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      FlutterError.onError = (FlutterErrorDetails details) {
        _writeCrashLog('FlutterError: ${details.exceptionAsString()}\n${details.stack}');
        FlutterError.presentError(details);
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        _writeCrashLog('PlatformError: $error\n$stack');
        return false;
      };
      runApp(const BudsApp());
    },
    (error, stack) {
      _writeCrashLog('ZoneError: $error\n$stack');
    },
  );
}

class BudsApp extends StatefulWidget {
  const BudsApp({super.key});

  @override
  State<BudsApp> createState() => _BudsAppState();
}

// ── Global model-loading overlay ────────────────────────────────────────────────

class _ModelLoadingOverlay extends StatefulWidget {
  const _ModelLoadingOverlay();

  @override
  State<_ModelLoadingOverlay> createState() => _ModelLoadingOverlayState();
}

class _ModelLoadingOverlayState extends State<_ModelLoadingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _scale = Tween<double>(begin: 0.92, end: 1.05).animate(
      CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = context.select<ModelsState, bool>((m) => m.isLoading);
    if (!isLoading) return const SizedBox.shrink();

    final c = BudsColors.of(context);
    return IgnorePointer(
      ignoring: false,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          color: c.background.withValues(alpha: 0.70),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: _scale,
                  child: SvgPicture.asset(
                    'assets/logo2.svg',
                    width: 96,
                    height: 96,
                    colorFilter: const ColorFilter.mode(
                      BudsColors.primary,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Startup splash — shown while async init runs ─────────────────────────────

class _StartupSplash extends StatefulWidget {
  const _StartupSplash();
  @override
  State<_StartupSplash> createState() => _StartupSplashState();
}

class _StartupSplashState extends State<_StartupSplash> {
  int _seconds = 0;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF1A1AFF), // bright blue — unmistakable
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Colors.white, strokeWidth: 3),
              const SizedBox(height: 24),
              Text(
                'Loading... ${_seconds}s',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────────

class _BudsAppState extends State<BudsApp> {
  late final LlmService _llmService;
  late final ModelsState _modelsState;
  late final LifecycleObserver _lifecycleObserver;
  final SettingsState _settings = SettingsState();
  final BudsState _budsState = BudsState();
  ChatState? _chatState;
  VoidCallback? _budsListener;
  bool _initialized = false;
  bool _termsAccepted = false;

  @override
  void initState() {
    super.initState();
    _settings.load();
    _llmService = LlmService();
    _modelsState = ModelsState(_llmService, _settings)..init();
    _lifecycleObserver = LifecycleObserver(_llmService, _modelsState, _settings);
    _asyncInit();
  }

  Future<void> _asyncInit() async {
    _writeCrashLog('[DIAG] asyncInit start');
    try {
      _termsAccepted = await TermsScreen.hasAccepted();
      _writeCrashLog('[DIAG] terms=$_termsAccepted');
    } catch (e) {
      _writeCrashLog('[DIAG] terms error: $e');
      _termsAccepted = false;
    }

    try {
      await BudStorage.init();
      _writeCrashLog('[DIAG] storage done');
    } catch (e) {
      _writeCrashLog('[DIAG] storage error: $e');
    }

    try {
      await Supabase.initialize(url: kSupabaseUrl, anonKey: kSupabaseAnonKey)
          .timeout(const Duration(seconds: 2));
      _writeCrashLog('[DIAG] supabase done');
    } catch (e) {
      _writeCrashLog('[DIAG] supabase timeout/error: $e');
    }

    unawaited(_budsState.load());

    const QuickActions().initialize((shortcutType) {
      if (shortcutType == 'new_chat') {
        _chatState?.clear();
      }
    });
    unawaited(const QuickActions().setShortcutItems([
      const ShortcutItem(type: 'new_chat', localizedTitle: 'New Chat'),
      const ShortcutItem(type: 'open_models', localizedTitle: 'Models'),
    ]));

    _writeCrashLog('[DIAG] calling setState initialized=true');
    if (mounted) setState(() => _initialized = true);
    _writeCrashLog('[DIAG] asyncInit complete');
  }

  @override
  void dispose() {
    if (_budsListener != null) {
      _budsState.removeListener(_budsListener!);
    }
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized) {
      _writeCrashLog('[DIAG] build: showing splash');
      return const _StartupSplash();
    }
    _writeCrashLog('[DIAG] build: initialized, termsAccepted=$_termsAccepted');

    if (kMaintenanceMode) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: BudsTheme.light,
        darkTheme: BudsTheme.dark,
        home: const MaintenanceScreen(),
      );
    }

    if (!_termsAccepted) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: BudsTheme.light,
        darkTheme: BudsTheme.dark,
        home: TermsScreen(
          onAccepted: () => setState(() => _termsAccepted = true),
        ),
      );
    }

    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsState>.value(value: _settings),
        ChangeNotifierProvider<ModelsState>.value(value: _modelsState),
        ChangeNotifierProvider<BudsState>.value(value: _budsState),
        ChangeNotifierProvider(
          create: (_) {
            _chatState ??= ChatState(_llmService, settings: _settings);
            final chatState = _chatState!;
            _modelsState.setChatState(chatState);
            _lifecycleObserver.chatState = chatState;
            chatState.activeBud = _budsState.activeBud;
            if (_budsListener == null) {
              _budsListener = () {
                chatState.activeBud = _budsState.activeBud;
              };
              _budsState.addListener(_budsListener!);
            }
            return chatState;
          },
        ),
      ],
      child: Consumer<SettingsState>(
        builder: (_, settings, __) {
          final locale = kSupportedLocales
              .where((l) => l.$2 == settings.languageCode)
              .map((l) => Locale(l.$2))
              .firstOrNull;

          return MaterialApp(
            title: 'Buds',
            debugShowCheckedModeBanner: false,
            theme: BudsTheme.light,
            darkTheme: BudsTheme.dark,
            themeMode: settings.isDarkTheme ? ThemeMode.dark : ThemeMode.light,
            locale: locale,
            home: const ChatScreen(),
            builder: (context, child) => Stack(
              children: [
                child!,
                const _ModelLoadingOverlay(),
              ],
            ),
          );
        },
      ),
    );
  }
}
