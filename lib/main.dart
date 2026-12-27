import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'services/app_updater.dart';
import 'services/wallet_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CercaApp());
}

class CercaBrand {
  static const Color emerald = Color(0xFFFFFFFF);
  static const Color mint = Color(0xFFD4D4D8);
  static const Color midnight = Color(0xFF0A0A0A);
  static const Color darkSurface = Color(0xFF161618);
  static const Color lightBg = Color(0xFFF6F6F7);
}

class CercaApp extends StatefulWidget {
  const CercaApp({super.key});

  @override
  State<CercaApp> createState() => _CercaAppState();
}

class _CercaAppState extends State<CercaApp> {
  final WalletStore _store = WalletStore();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  bool _updateChecked = false;
  bool _splashDone = false;

  @override
  void initState() {
    super.initState();
    _store.init().then((_) => _checkAppUpdate());
    Future.delayed(const Duration(milliseconds: 2100), () {
      if (mounted) {
        setState(() => _splashDone = true);
      }
    });
  }

  Future<void> _checkAppUpdate() async {
    if (_updateChecked) return;
    _updateChecked = true;
    final update = await AppUpdater.checkForUpdate(_store.serverUrl);
    if (update == null || !mounted) return;
    final ctx = _navigatorKey.currentContext;
    if (ctx != null && ctx.mounted) {
      await AppUpdater.showUpdateDialog(ctx, update);
    }
  }

  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final showSplash = !_store.initialized || !_splashDone;
        final Widget screen = showSplash
            ? const _AnimatedSplash(key: ValueKey('splash'))
            : !_store.isLoggedIn
                ? AuthScreen(key: const ValueKey('auth'), store: _store)
                : HomeScreen(key: const ValueKey('home'), store: _store);

        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: 'Cerca',
          debugShowCheckedModeBanner: false,
          themeMode: _store.isDarkMode ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            scaffoldBackgroundColor: CercaBrand.lightBg,
            fontFamily: 'Roboto',
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF0A0A0A),
              primary: const Color(0xFF0A0A0A),
              secondary: const Color(0xFF27272A),
            ),
          ),
          darkTheme: ThemeData(
            scaffoldBackgroundColor: CercaBrand.midnight,
            fontFamily: 'Roboto',
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.white,
              brightness: Brightness.dark,
              primary: Colors.white,
              surface: CercaBrand.darkSurface,
            ),
          ),
          home: AnimatedSwitcher(
            duration: const Duration(milliseconds: 480),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) {
              return FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.97, end: 1.0).animate(animation),
                  child: child,
                ),
              );
            },
            child: screen,
          ),
        );
      },
    );
  }
}

class _AnimatedSplash extends StatefulWidget {
  const _AnimatedSplash({super.key});

  @override
  State<_AnimatedSplash> createState() => _AnimatedSplashState();
}

class _AnimatedSplashState extends State<_AnimatedSplash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _arcProgress;
  late final Animation<double> _logoReveal;
  late final Animation<double> _rippleProgress;
  late final Animation<double> _textReveal;
  late final Animation<double> _shimmerProgress;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1900),
    )..forward();

    _arcProgress = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.0, 0.52, curve: Curves.easeOutCubic),
    );
    _logoReveal = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.28, 0.68, curve: Curves.easeOutBack),
    );
    _rippleProgress = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.32, 0.92, curve: Curves.easeOutQuart),
    );
    _textReveal = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.45, 0.85, curve: Curves.easeOutCubic),
    );
    _shimmerProgress = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.62, 1.0, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: CercaBrand.midnight,
      body: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          final glowStrength = (0.18 + 0.16 * _arcProgress.value).clamp(0.0, 0.35);
          final letterSpacing = 7.0 - (7.8 * _textReveal.value);
          final textOffsetY = 22.0 * (1.0 - _textReveal.value);

          return Container(
            width: double.infinity,
            height: double.infinity,
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0, -0.1),
                radius: 0.95,
                colors: [
                  Colors.white.withValues(alpha: glowStrength * 0.45),
                  const Color(0xFF121214),
                  CercaBrand.midnight,
                ],
                stops: const [0.0, 0.45, 1.0],
              ),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 220,
                    height: 220,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Ondas expansivas tipo señal NFC + arcos geométricos trazados
                        CustomPaint(
                          size: const Size(220, 220),
                          painter: _NfcSplashPainter(
                            arcProgress: _arcProgress.value,
                            rippleProgress: _rippleProgress.value,
                          ),
                        ),
                        // Logo Cerca entrando con suavidad y halo esmeralda
                        Opacity(
                          opacity: _logoReveal.value.clamp(0.0, 1.0),
                          child: Transform.scale(
                            scale: 0.72 + (0.28 * _logoReveal.value),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(28),
                                boxShadow: [
                                  BoxShadow(
                                    color: CercaBrand.emerald.withValues(
                                      alpha: 0.32 * _logoReveal.value.clamp(0.0, 1.0),
                                    ),
                                    blurRadius: 34,
                                    spreadRadius: 2,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(28),
                                child: Image.asset(
                                  'assets/icon/cerca_icon.png',
                                  width: 104,
                                  height: 104,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Opacity(
                    opacity: _textReveal.value.clamp(0.0, 1.0),
                    child: Transform.translate(
                      offset: Offset(0, textOffsetY),
                      child: Column(
                        children: [
                          ShaderMask(
                            shaderCallback: (bounds) {
                              final shift = -0.6 + (2.2 * _shimmerProgress.value);
                              return LinearGradient(
                                begin: Alignment(shift - 0.5, 0),
                                end: Alignment(shift + 0.5, 0),
                                colors: const [
                                  Colors.white,
                                  CercaBrand.mint,
                                  Colors.white,
                                ],
                              ).createShader(bounds);
                            },
                            child: Text(
                              'Cerca',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 34,
                                fontWeight: FontWeight.w900,
                                letterSpacing: letterSpacing,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: const BoxDecoration(
                                  color: CercaBrand.emerald,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'PAGOS CERCANOS · SIN INTERNET',
                                style: TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.8,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _NfcSplashPainter extends CustomPainter {
  final double arcProgress;
  final double rippleProgress;

  _NfcSplashPainter({
    required this.arcProgress,
    required this.rippleProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // 1. Dos ondas de pulso NFC concéntricas expandiéndose
    if (rippleProgress > 0) {
      for (var i = 0; i < 2; i++) {
        final t = ((rippleProgress - (i * 0.22)) / 0.78).clamp(0.0, 1.0);
        if (t <= 0) continue;
        final radius = 56.0 + (52.0 * t);
        final alpha = (1.0 - t) * (i == 0 ? 0.5 : 0.32);
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2 - (1.0 * t)
          ..color = CercaBrand.emerald.withValues(alpha: alpha);
        canvas.drawCircle(center, radius, paint);
      }
    }

    // 2. Tres arcos geométricos en forma de "C" trazándose progresivamente
    final arcConfigs = [
      (radius: 66.0, width: 3.0, delay: 0.0, alpha: 0.85),
      (radius: 78.0, width: 2.2, delay: 0.14, alpha: 0.55),
      (radius: 90.0, width: 1.6, delay: 0.28, alpha: 0.30),
    ];

    for (final cfg in arcConfigs) {
      final localT = ((arcProgress - cfg.delay) / (1.0 - cfg.delay)).clamp(0.0, 1.0);
      if (localT <= 0) continue;

      final rect = Rect.fromCircle(center: center, radius: cfg.radius);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = cfg.width
        ..shader = const SweepGradient(
          colors: [CercaBrand.emerald, CercaBrand.mint, CercaBrand.emerald],
        ).createShader(rect)
        ..color = CercaBrand.emerald.withValues(alpha: cfg.alpha);

      // Arco abierto hacia la derecha (forma de "C")
      const startAngle = math.pi * 0.28;
      const fullSweep = math.pi * 1.44;
      final fadeOut = (1.0 - (rippleProgress * 0.65)).clamp(0.18, 1.0);
      paint.color = CercaBrand.emerald.withValues(alpha: cfg.alpha * fadeOut);
      canvas.drawArc(rect, startAngle, fullSweep * localT, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _NfcSplashPainter oldDelegate) {
    return oldDelegate.arcProgress != arcProgress ||
        oldDelegate.rippleProgress != rippleProgress;
  }
}
