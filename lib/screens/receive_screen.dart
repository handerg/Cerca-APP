import 'package:material_ui/material_ui.dart';

import '../sdk/cerca_sdk.dart';
import '../services/nfc_hce_service.dart';
import '../services/wallet_store.dart';

class ReceiveScreen extends StatefulWidget {
  final WalletStore store;

  const ReceiveScreen({super.key, required this.store});

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  bool _processing = false;
  bool _startingReader = true;
  bool _nfcListening = false;
  String? _readerError;

  @override
  void initState() {
    super.initState();
    _startSilentNfcListener();
  }

  @override
  void dispose() {
    NfcHceService.stopReader();
    super.dispose();
  }

  Future<void> _startSilentNfcListener() async {
    if (mounted) {
      setState(() {
        _startingReader = true;
        _readerError = null;
      });
    }
    final started = await NfcHceService.startReader(
      onTokenReceived: (raw) => _handleRawPayload(raw),
      onError: (message) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
        );
      },
    );
    if (mounted) {
      setState(() {
        _startingReader = false;
        _nfcListening = started;
        _readerError = started ? null : 'No se pudo activar NFC. Comprueba que tu teléfono tenga NFC y que esté encendido.';
      });
    }
  }

  Future<void> _handleRawPayload(String raw) async {
    if (_processing || !mounted) return;
    setState(() => _processing = true);

    try {
      final token = await widget.store.claimIncomingToken(raw);
      if (_nfcListening) {
        await NfcHceService.stopReader();
        _nfcListening = false;
      }
      if (!mounted) return;
      await _showSuccessSheet(token);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: const Color(0xFFDC2626),
          behavior: SnackBarBehavior.floating,
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _showSuccessSheet(OfflinePaymentToken token) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      isDismissible: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: const BoxDecoration(
                color: Color(0xFFDCFCE7),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.verified_rounded,
                color: Color(0xFF00C46B),
                size: 38,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Pago recibido',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            Text(
              '+\$${token.amount.toStringAsFixed(2)}',
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w900,
                color: Color(0xFF00C46B),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${token.concept} · De ${token.fromUser}',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.black54, fontSize: 14),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFFF5F6F8),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.shield_outlined,
                    size: 15,
                    color: Color(0xFF00C46B),
                  ),
                  SizedBox(width: 6),
                  Text(
                    'Firma criptográfica Ed25519 verificada',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF111111),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text(
                  'Listo',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF111111),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  IconButton(
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white12,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Expanded(
                    child: Text(
                      'Recibir pago',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
            const Spacer(),
            Container(
              width: 190,
              height: 190,
              decoration: BoxDecoration(
                color: const Color(0xFFFFE600).withValues(alpha: 0.1),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFFFE600), width: 2),
              ),
              child: const Icon(
                Icons.contactless_rounded,
                color: Color(0xFFFFE600),
                size: 96,
              ),
            ),
            const SizedBox(height: 28),
            Text(
              _nfcListening ? 'Listo para recibir' : 'Activa NFC para recibir',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 36),
              child: Text(
                _readerError ?? 'Mantén esta pantalla abierta y acerca la parte trasera de ambos teléfonos.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _readerError == null
                      ? Colors.white.withValues(alpha: 0.72)
                      : const Color(0xFFFCA5A5),
                  fontSize: 14,
                ),
              ),
            ),
            if (_readerError != null) ...[
              const SizedBox(height: 18),
              OutlinedButton.icon(
                onPressed: _startingReader ? null : _startSilentNfcListener,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Intentar de nuevo'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFFE600),
                  side: const BorderSide(color: Color(0xFFFFE600)),
                ),
              ),
            ],
            const Spacer(),
            Container(
              margin: const EdgeInsets.all(20),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_startingReader || _processing)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFFFFE600),
                      ),
                    )
                  else
                    Icon(
                      _nfcListening
                          ? Icons.check_circle_rounded
                          : Icons.info_outline_rounded,
                      color: _nfcListening
                          ? const Color(0xFF00C46B)
                          : const Color(0xFFFCA5A5),
                      size: 20,
                    ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      _processing
                          ? 'Verificando pago…'
                          : _startingReader
                          ? 'Activando lector NFC…'
                          : _nfcListening
                          ? 'NFC activo · Pago sin internet'
                          : 'El lector NFC está inactivo',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
