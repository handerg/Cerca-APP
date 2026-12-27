import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../sdk/cerca_sdk.dart';
import '../services/nfc_hce_service.dart';
import '../services/wallet_store.dart';

enum _ReceiveStage { form, sendingRequest, waitingPayment }

class ReceiveScreen extends StatefulWidget {
  final WalletStore store;

  const ReceiveScreen({super.key, required this.store});

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  final _amountCtrl = TextEditingController();
  final _conceptCtrl = TextEditingController();

  _ReceiveStage _stage = _ReceiveStage.form;
  bool _processing = false;
  String? _statusError;
  double? _requestedAmount;
  String _requestedConcept = 'Pago Cerca';
  Timer? _onlinePollTimer;
  Set<String> _knownTxIds = {};
  bool _pollingOnline = false;

  @override
  void dispose() {
    _onlinePollTimer?.cancel();
    _amountCtrl.dispose();
    _conceptCtrl.dispose();
    NfcHceService.stopEmulation();
    NfcHceService.stopReader();
    super.dispose();
  }

  Future<void> _startRequestCharge() async {
    final amount = double.tryParse(
      _amountCtrl.text.trim().replaceAll(',', '.'),
    );
    if (amount == null || amount <= 0) {
      setState(() => _statusError = 'Ingresa un monto válido mayor a \$0');
      return;
    }

    final account = widget.store.cedula;
    final name = widget.store.name ?? 'Usuario Cerca';
    if (account == null) return;

    final hceSupported = await NfcHceService.isHceSupported();
    if (!hceSupported) {
      if (mounted) {
        setState(
          () => _statusError =
              'Activa NFC en tu teléfono para solicitar cobros cercanos.',
        );
      }
      return;
    }

    final concept = _conceptCtrl.text.trim().isEmpty
        ? 'Pago Cerca'
        : _conceptCtrl.text.trim();

    final requestPayload = jsonEncode({
      'kind': 'cerca_payment_request',
      'toUser': account,
      'toName': name,
      'amount': amount,
      'concept': concept,
    });

    await NfcHceService.stopReader();
    final started = await NfcHceService.startEmulation(
      payload: requestPayload,
      onDelivered: () async {
        await NfcHceService.stopEmulation();
        if (!mounted) return;
        await _startWaitingPayment();
      },
    );

    if (!mounted) return;
    if (!started) {
      setState(
        () => _statusError = 'No se pudo iniciar NFC. Inténtalo de nuevo.',
      );
      return;
    }

    setState(() {
      _statusError = null;
      _requestedAmount = amount;
      _requestedConcept = concept;
      _stage = _ReceiveStage.sendingRequest;
    });
  }

  Future<void> _startWaitingPayment() async {
    final account = widget.store.cedula;
    if (account == null) return;

    await NfcHceService.stopEmulation();
    _knownTxIds = widget.store.allTransactions.map((t) => t.txId).toSet();
    _startOnlinePaymentPoll();

    final started = await NfcHceService.startReader(
      account: account,
      onTokenReceived: (raw) => _handleRawPayload(raw),
      onError: (message) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
        );
      },
    );

    if (!mounted) return;
    setState(() {
      _stage = _ReceiveStage.waitingPayment;
      _statusError = started
          ? null
          : 'No se pudo activar el lector NFC. Comprueba que esté encendido.';
    });
  }

  void _startOnlinePaymentPoll() {
    _onlinePollTimer?.cancel();
    _onlinePollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || _processing || _pollingOnline || _stage != _ReceiveStage.waitingPayment) {
        return;
      }
      _pollingOnline = true;
      try {
        final ok = await widget.store.syncWithServer(silent: true);
        if (!ok || !mounted || _processing) return;
        for (final tx in widget.store.allTransactions) {
          if (!_knownTxIds.contains(tx.txId) && tx.amount > 0 && tx.type == 'payment') {
            _processing = true;
            _onlinePollTimer?.cancel();
            await NfcHceService.stopReader();
            HapticFeedback.heavyImpact();
            SystemSound.play(SystemSoundType.click);
            if (!mounted) return;
            await _showOnlineSuccessSheet(tx);
            if (mounted) Navigator.of(context).pop(true);
            return;
          }
        }
      } finally {
        _pollingOnline = false;
      }
    });
  }

  Future<void> _showOnlineSuccessSheet(WalletTransaction tx) async {
    final isDark = widget.store.isDarkMode;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: isDark ? const Color(0xFF161618) : Colors.white,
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
              '¡Pago recibido al instante!',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            Text(
              '\$${tx.amount.toStringAsFixed(2)}',
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w900,
                color: Color(0xFF00C46B),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${tx.title}${tx.subtitle.isNotEmpty ? ' · ${tx.subtitle}' : ''}',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isDark ? Colors.white70 : Colors.black54,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isDark ? Colors.white : const Color(0xFF0A0A0A),
                  foregroundColor: isDark ? const Color(0xFF0A0A0A) : Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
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

  Future<void> _resetToForm() async {
    _onlinePollTimer?.cancel();
    await NfcHceService.stopEmulation();
    await NfcHceService.stopReader();
    if (!mounted) return;
    setState(() {
      _stage = _ReceiveStage.form;
      _statusError = null;
      _processing = false;
    });
  }

  Future<void> _handleRawPayload(String raw) async {
    if (_processing || !mounted) return;
    setState(() => _processing = true);

    try {
      final token = await widget.store.claimIncomingToken(raw);
      await NfcHceService.stopReader();
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.click);
      if (!mounted) return;
      await _showSuccessSheet(token);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final msg = e is FormatException
          ? e.message
          : e.toString().replaceFirst('Exception: ', '');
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
    final isDark = widget.store.isDarkMode;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: isDark ? const Color(0xFF161618) : Colors.white,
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
              '\$${token.amount.toStringAsFixed(2)}',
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
              style: TextStyle(
                color: isDark ? Colors.white70 : Colors.black54,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF262B36)
                    : const Color(0xFFF5F6F8),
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
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isDark ? Colors.white : const Color(0xFF0A0A0A),
                  foregroundColor: isDark ? const Color(0xFF0A0A0A) : Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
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
    final isDark = widget.store.isDarkMode;
    final bg = isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF5F6F8);
    final card = isDark ? const Color(0xFF161618) : Colors.white;
    final textPrimary = isDark ? Colors.white : const Color(0xFF0A0A0A);
    final textMuted = isDark ? Colors.white60 : Colors.black54;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        title: Text(
          'Recibir pago',
          style: TextStyle(fontWeight: FontWeight.w900, color: textPrimary),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: _stage == _ReceiveStage.form
              ? _buildForm(card, textPrimary, textMuted, isDark)
              : _buildNfcStage(card, textPrimary, textMuted),
        ),
      ),
    );
  }

  Widget _buildForm(
    Color card,
    Color textPrimary,
    Color textMuted,
    bool isDark,
  ) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(26),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '¿Cuánto vas a cobrar?',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Al acercar los teléfonos, el pagador verá tu nombre (${widget.store.name ?? ''}) y el monto para confirmar con su huella.',
            style: TextStyle(fontSize: 13, color: textMuted),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _amountCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              color: textPrimary,
            ),
            decoration: InputDecoration(
              prefixText: '\$ ',
              prefixStyle: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w900,
                color: textPrimary,
              ),
              hintText: '0.00',
              filled: true,
              fillColor: isDark
                  ? const Color(0xFF262B36)
                  : const Color(0xFFF5F6F8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [1, 2, 5, 10, 20].map((val) {
              return ActionChip(
                backgroundColor: isDark
                    ? const Color(0xFF262B36)
                    : const Color(0xFFF5F6F8),
                side: BorderSide.none,
                shape: const StadiumBorder(),
                label: Text(
                  '\$$val',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: textPrimary,
                  ),
                ),
                onPressed: () {
                  _amountCtrl.text = val.toStringAsFixed(2);
                  setState(() => _statusError = null);
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _conceptCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(color: textPrimary),
            decoration: InputDecoration(
              labelText: 'Concepto (opcional)',
              hintText: 'Ej. Café, Pasaje, Almuerzo',
              filled: true,
              fillColor: isDark
                  ? const Color(0xFF262B36)
                  : const Color(0xFFF5F6F8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          if (_statusError != null) ...[
            const SizedBox(height: 12),
            Text(
              _statusError!,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 20),
          SizedBox(
            height: 54,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark ? Colors.white : const Color(0xFF0A0A0A),
                foregroundColor: isDark ? const Color(0xFF0A0A0A) : Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              icon: const Icon(Icons.contactless_rounded),
              label: const Text(
                'Solicitar cobro por NFC',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              onPressed: _startRequestCharge,
            ),
          ),
          const SizedBox(height: 10),
          TextButton(
            onPressed: _startWaitingPayment,
            child: Text(
              'O esperar un pago directo sin monto previo',
              style: TextStyle(color: textMuted, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNfcStage(Color card, Color textPrimary, Color textMuted) {
    final isSending = _stage == _ReceiveStage.sendingRequest;
    return Container(
      padding: const EdgeInsets.all(26),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(26),
      ),
      child: Column(
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: isSending
                  ? (widget.store.isDarkMode ? Colors.white : const Color(0xFF0A0A0A))
                  : const Color(0xFFDCFCE7),
              shape: BoxShape.circle,
            ),
            child: Icon(
              isSending ? Icons.contactless_rounded : Icons.fingerprint_rounded,
              size: 44,
              color: isSending
                  ? (widget.store.isDarkMode ? const Color(0xFF0A0A0A) : Colors.white)
                  : const Color(0xFF00C46B),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            isSending
                ? 'Paso 1: Acerca el teléfono del pagador'
                : 'Paso 2: Esperando confirmación con huella',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          if (_requestedAmount != null)
            Text(
              '\$${_requestedAmount!.toStringAsFixed(2)} · $_requestedConcept',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Color(0xFF00C46B),
              ),
            ),
          const SizedBox(height: 10),
          Text(
            isSending
                ? 'Al acercar los teléfonos, al pagador le saldrá tu nombre y el monto para confirmar.'
                : 'Cuando el pagador ponga su huella, el cobro llegará solo si hay señal (o acérquenlos 1 segundo si están sin internet).',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: textMuted),
          ),
          if (_statusError != null) ...[
            const SizedBox(height: 14),
            Text(
              _statusError!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 22),
          OutlinedButton(
            onPressed: _resetToForm,
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
  }
}
