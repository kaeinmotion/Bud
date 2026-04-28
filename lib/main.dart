import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'app/colors.dart';
import 'app/theme.dart';
import 'app/constants.dart';
import 'services/bud_storage.dart';
import 'services/llm_service.dart';
import 'services/lifecycle_observer.dart';
import 'state/models_state.dart';
import 'state/chat_state.dart';
import 'state/settings_state.dart';
import 'state/buds_state.dart';
import 'screens/chat_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await BudStorage.init();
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

// ────────────────────────────────────────────────────────────────────────────────

class _BudsAppState extends State<BudsApp> {
  late final LlmService _llmService;
  late final ModelsState _modelsState;
  late final LifecycleObserver _lifecycleObserver;
  final SettingsState _settings = SettingsState();
  final BudsState _budsState = BudsState();

  @override
  void initState() {
    super.initState();
    _llmService = LlmService();
    _modelsState = ModelsState(_llmService, _settings)..init();
    _lifecycleObserver = LifecycleObserver(_llmService, _modelsState, _settings);
    _settings.load();
    _budsState.load();
  }

  @override
  void dispose() {
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsState>.value(value: _settings),
        ChangeNotifierProvider<ModelsState>.value(value: _modelsState),
        ChangeNotifierProvider<BudsState>.value(value: _budsState),
        ChangeNotifierProvider(
          create: (_) {
            final chatState = ChatState(_llmService);
            _modelsState.setChatState(chatState);
            _lifecycleObserver.chatState = chatState;
            // Restore active bud so system prompt is applied from first message.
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
