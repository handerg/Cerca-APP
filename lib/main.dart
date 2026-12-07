import 'package:material_ui/material_ui.dart';
import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'services/wallet_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CercaApp());
}

class CercaApp extends StatefulWidget {
  const CercaApp({super.key});

  @override
  State<CercaApp> createState() => _CercaAppState();
}

class _CercaAppState extends State<CercaApp> {
  final WalletStore _store = WalletStore();

  @override
  void initState() {
    super.initState();
    _store.init();
  }

  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cerca',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: const Color(0xFFF5F6F8),
        fontFamily: 'Roboto',
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF111111),
          primary: const Color(0xFF111111),
        ),
      ),
      home: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          if (!_store.initialized) {
            return Scaffold(
              backgroundColor: const Color(0xFF111111),
              body: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: Image.asset(
                    'assets/icon/cerca_icon.png',
                    width: 92,
                    height: 92,
                  ),
                ),
              ),
            );
          }
          if (!_store.isLoggedIn) {
            return AuthScreen(store: _store);
          }
          return HomeScreen(store: _store);
        },
      ),
    );
  }
}
