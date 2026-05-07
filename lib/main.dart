import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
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

// Call runApp immediately — no awaits in main so the UI renders right away.
// All async startup work happens inside _BudsAppState._asyncInit().
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BudsApp());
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

class _StartupSplash extends StatelessWidget {
  const _StartupSplash();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Color(0xFF0D0D0D),
        body: Center(
          child: CircularProgressIndicator(
            color: BudsColors.primary,
            strokeWidth: 2,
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
  bool _initialized = false;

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
    // File-system migrations — fast, doesn't need Supabase.
    await BudStorage.init();

    // Supabase — cap at 8 s; the app works offline without it.
    try {
      await Supabase.initialize(url: kSupabaseUrl, anonKey: kSupabaseAnonKey)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Continue; BudsState falls back to the bundled catalog.
    }

    // Load buds catalog (and installed buds) now that Supabase is ready.
    unawaited(_budsState.load());

    if (mounted) setState(() => _initialized = true);
  }

  @override
  void dispose() {
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized) return const _StartupSplash();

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
            _budsState.addListener(() {
              chatState.activeBud = _budsState.activeBud;
            });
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
