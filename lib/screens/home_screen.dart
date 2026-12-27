import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../sdk/cerca_sdk.dart';
import '../services/nfc_hce_service.dart';
import '../services/wallet_store.dart';
import 'profile_screen.dart';
import 'receive_screen.dart';
import 'requests_screen.dart';

class HomeScreen extends StatefulWidget {
  final WalletStore store;

  const HomeScreen({super.key, required this.store});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _auth = LocalAuthentication();
  final _pageController = PageController(viewportFraction: 0.88);

  bool _hideBalance = false;
  int _activeCard = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _openPaySheet() async {
    final isDark = widget.store.isDarkMode;
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF161618) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _TapToPaySheet(store: widget.store),
    );

    if (result == null || !mounted) return;
    if (result['manual'] == true) {
      await _openManualPaySheet();
      return;
    }
    await _authenticateAndSignPayment(
      toUser: result['toUser'] as String,
      toName: result['toName'] as String?,
      amount: result['amount'] as double,
      concept: result['concept'] as String,
    );
  }

  Future<void> _openManualPaySheet() async {
    final isDark = widget.store.isDarkMode;
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF161618) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _PaySheet(store: widget.store),
    );

    if (result == null || !mounted) return;
    await _authenticateAndSignPayment(
      toUser: result['toUser'] as String,
      amount: result['amount'] as double,
      concept: result['concept'] as String,
    );
  }

  Future<void> _authenticateAndSignPayment({
    required String toUser,
    String? toName,
    required double amount,
    required String concept,
  }) async {
    bool authenticated = false;
    try {
      final canCheck =
          await _auth.canCheckBiometrics || await _auth.isDeviceSupported();
      if (canCheck) {
        final targetLabel = (toName != null && toName.isNotEmpty)
            ? toName
            : toUser;
        authenticated = await _auth.authenticate(
          localizedReason:
              'Confirma el pago de \$${amount.toStringAsFixed(2)} a $targetLabel',
          options: const AuthenticationOptions(
            biometricOnly: false,
            stickyAuth: true,
          ),
        );
      } else {
        authenticated = true;
      }
    } catch (e) {
      _showMsg('No se pudo validar tu identidad: $e', isError: true);
      return;
    }

    if (!authenticated || !mounted) return;

    try {
      final token = await widget.store.prepareOutgoingPayment(
        toUser: toUser,
        amount: amount,
        concept: concept,
      );
      if (!mounted) return;

      // Si hay internet, liquidar directamente en el servidor sin pedir segundo toque NFC
      if (widget.store.isOnline) {
        await widget.store.commitOutgoingPayment(token);
        final synced = await widget.store.syncWithServer(silent: true);
        if (!mounted) return;
        if (synced) {
          HapticFeedback.heavyImpact();
          SystemSound.play(SystemSoundType.click);
          final label = (toName != null && toName.isNotEmpty) ? toName : toUser;
          _showMsg('¡Pago de \$${amount.toStringAsFixed(2)} enviado a $label!');
          return;
        }
        // Si falló la red justo en este momento, continuar con entrega NFC offline
        await _showSignedTokenSheet(token, alreadyCommitted: true);
        return;
      }

      await _showSignedTokenSheet(token);
    } on FormatException catch (error) {
      _showMsg(error.message, isError: true);
    }
  }

  Future<void> _showSignedTokenSheet(
    OfflinePaymentToken token, {
    bool alreadyCommitted = false,
  }) async {
    final encoded = jsonEncode(token.toJson());
    final hceSupported = await NfcHceService.isHceSupported();
    if (!hceSupported) {
      if (mounted) {
        _showMsg(
          'Este teléfono no tiene NFC activo o no admite pagos NFC. Activa NFC e inténtalo de nuevo.',
          isError: true,
        );
      }
      return;
    }

    bool sheetOpen = false;
    bool delivered = false;

    final started = await NfcHceService.startEmulation(
      payload: encoded,
      onDelivered: () async {
        if (delivered) return;
        delivered = true;
        if (!alreadyCommitted) {
          try {
            await widget.store.commitOutgoingPayment(token);
          } catch (_) {
            if (sheetOpen && mounted) Navigator.of(context).pop();
            _showMsg(
              'No se guardó el pago en este teléfono. Revisa el historial al sincronizar.',
              isError: true,
            );
            return;
          }
        }
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.click);
        if (sheetOpen && mounted) Navigator.of(context).pop();
        _showMsg('Pago entregado por NFC · Pendiente de liquidación');
      },
    );
    if (!started) {
      await NfcHceService.stopEmulation();
      if (mounted) {
        _showMsg(
          'No se pudo iniciar el pago NFC. Inténtalo otra vez.',
          isError: true,
        );
      }
      return;
    }

    if (!mounted || delivered) {
      await NfcHceService.stopEmulation();
      return;
    }

    sheetOpen = true;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.black12,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Listo para pagar',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 4),
            Text(
              '\$${token.amount.toStringAsFixed(2)} · ${token.concept}',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.black87,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF4F4F5),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0xFF18181B)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.contactless_rounded,
                    size: 18,
                    color: Color(0xFF0A0A0A),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Acerca tu teléfono al teléfono que cobra',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0A0A0A),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'El pago está firmado para ${token.toUser}. Se liquidará al sincronizar.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.black54,
                  side: const BorderSide(color: Color(0xFFE5E7EB)),
                ),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text(
                  'Cancelar pago',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    sheetOpen = false;
    await NfcHceService.stopEmulation();

    if (!delivered && mounted) {
      _showMsg('Transferencia NFC cerrada. Revisa el historial al sincronizar.');
    }
  }

  Future<void> _openReceiveScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReceiveScreen(store: widget.store),
      ),
    );
  }

  Future<void> _manualSync() async {
    final ok = await widget.store.syncWithServer();
    if (!mounted) return;
    if (ok) {
      _showMsg('Saldo y movimientos sincronizados');
    } else {
      _showMsg(
        widget.store.lastSyncError ?? 'Sin conexión con el servidor',
        isError: true,
      );
    }
  }

  Future<void> _openProfileSheet() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProfileScreen(store: widget.store),
      ),
    );
  }

  void _openTxDetail(WalletTransaction tx) {
    final dt = DateTime.fromMillisecondsSinceEpoch(tx.timestamp);
    final dateStr =
        '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year} · ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.black12,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              tx.title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 4),
            Text(
              '${tx.amount > 0 ? '+' : ''}\$${tx.amount.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w900,
                color: tx.amount > 0
                    ? const Color(0xFF00C46B)
                    : const Color(0xFF0A0A0A),
              ),
            ),
            const SizedBox(height: 18),
            _DetailRow('Referencia', tx.txId),
            if (tx.subtitle.isNotEmpty) _DetailRow('Detalle', tx.subtitle),
            _DetailRow('Fecha', dateStr),
            _DetailRow(
              'Estado',
              tx.statusLabel,
            ),
            if (tx.rejectionMessage case final message?)
              _DetailRow('Motivo', message),
            _DetailRow('Seguridad', 'Verificado con Ed25519'),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: widget.store.isDarkMode
                      ? Colors.white
                      : const Color(0xFF0A0A0A),
                  foregroundColor: widget.store.isDarkMode
                      ? const Color(0xFF0A0A0A)
                      : Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text(
                  'Copiar comprobante para WhatsApp',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                onPressed: () async {
                  final receipt = [
                    '✅ COMPROBANTE CERCA',
                    'Monto: ${tx.amount > 0 ? '+' : ''}\$${tx.amount.toStringAsFixed(2)}',
                    'Concepto: ${tx.title}',
                    if (tx.subtitle.isNotEmpty) 'Detalle: ${tx.subtitle}',
                    'Fecha: $dateStr',
                    'Referencia: ${tx.txId}',
                    'Estado: ${tx.statusLabel}',
                  ].join('\n');
                  await Clipboard.setData(ClipboardData(text: receipt));
                  HapticFeedback.lightImpact();
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  _showMsg('Comprobante copiado listo para pegar en WhatsApp');
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMsg(String text, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: isError
            ? const Color(0xFFDC2626)
            : const Color(0xFF0A0A0A),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String _formatLastSync(DateTime? dt) {
    if (dt == null) return 'Sin sincronizar aún';
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return 'Actualizado hace un momento';
    if (diff.inMinutes < 60) return 'Actualizado hace ${diff.inMinutes} min';
    return 'Actualizado a las ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _formatTxTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hhmm =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return 'Hoy, $hhmm';
    }
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}, $hhmm';
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final txs = store.allTransactions;
    final isDark = store.isDarkMode;
    final surfaceColor = isDark ? const Color(0xFF161618) : Colors.white;
    final primaryText = isDark ? Colors.white : const Color(0xFF0A0A0A);
    final mutedText = isDark ? Colors.white60 : Colors.black45;
    final subtleDivider = isDark ? const Color(0xFF2A2F3A) : const Color(0xFFF1F2F4);

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF5F6F8),
      body: SafeArea(
        child: RefreshIndicator(
          color: Colors.white,
          backgroundColor: const Color(0xFF0A0A0A),
          onRefresh: () async => _manualSync(),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(vertical: 14),
            children: [
              // Encabezado
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.asset(
                            'assets/icon/cerca_icon.png',
                            width: 34,
                            height: 34,
                            fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          'Cerca',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        IconButton(
                          tooltip: isDark ? 'Modo claro' : 'Modo oscuro',
                          onPressed: store.toggleDarkMode,
                          icon: Icon(
                            isDark
                                ? Icons.light_mode_rounded
                                : Icons.dark_mode_rounded,
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF0A0A0A),
                          ),
                        ),
                        _SyncBadge(
                          isSyncing: store.isSyncing,
                          isOnline: store.isOnline,
                          pendingCount: store.pendingCount,
                          onTap: _manualSync,
                        ),
                        const SizedBox(width: 10),
                        GestureDetector(
                          onTap: _openProfileSheet,
                          child: CircleAvatar(
                            radius: 19,
                            backgroundColor: isDark
                                ? Colors.white
                                : const Color(0xFF0A0A0A),
                            backgroundImage: (store.avatarBase64 != null &&
                                    store.avatarBase64!.isNotEmpty)
                                ? MemoryImage(base64Decode(store.avatarBase64!))
                                : null,
                            child: (store.avatarBase64 == null ||
                                    store.avatarBase64!.isEmpty)
                                ? Text(
                                    store.initials,
                                    style: TextStyle(
                                      color: isDark
                                          ? const Color(0xFF0A0A0A)
                                          : Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // Tarjeta de saldo limpia
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 20),
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              store.name ?? '',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: primaryText,
                              ),
                            ),
                            Text(
                              store.cedula ?? '',
                              style: TextStyle(
                                fontSize: 12,
                                color: mutedText,
                              ),
                            ),
                          ],
                        ),
                        IconButton(
                          icon: Icon(
                            _hideBalance
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 20,
                            color: mutedText,
                          ),
                          onPressed: () =>
                              setState(() => _hideBalance = !_hideBalance),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Saldo disponible',
                      style: TextStyle(fontSize: 13, color: mutedText),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _hideBalance
                          ? '••••••'
                          : '\$ ${store.balance.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 38,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -1.0,
                        color: primaryText,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Icon(
                          store.pendingCount > 0
                              ? Icons.schedule_rounded
                              : Icons.check_circle_outline_rounded,
                          size: 14,
                          color: store.pendingCount > 0
                              ? const Color(0xFFD97706)
                              : const Color(0xFF00C46B),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            store.pendingCount > 0
                                ? '${store.pendingCount} movimiento(s) pendiente(s) de sincronizar'
                                : _formatLastSync(store.lastSyncAt),
                            style: TextStyle(
                              fontSize: 12,
                              color: mutedText,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Accesos rápidos Recargar / Retirar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: surfaceColor,
                          foregroundColor: primaryText,
                          side: BorderSide(
                            color: isDark ? Colors.white12 : Colors.black12,
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                        label: const Text(
                          'Recargar',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => RequestsScreen(
                              store: store,
                              initialType: 'topup',
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: surfaceColor,
                          foregroundColor: primaryText,
                          side: BorderSide(
                            color: isDark ? Colors.white12 : Colors.black12,
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.account_balance_outlined, size: 18),
                        label: const Text(
                          'Retirar',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => RequestsScreen(
                              store: store,
                              initialType: 'withdraw',
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Carrusel Pagar / Recibir
              SizedBox(
                height: 196,
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _activeCard = i),
                  children: [
                    _ActionCard(
                      color: isDark ? Colors.white : const Color(0xFF0A0A0A),
                      textColor: isDark ? const Color(0xFF0A0A0A) : Colors.white,
                      title: 'Pagar',
                      subtitle: 'Acerca tu teléfono y paga sin internet →',
                      icon: Icons.contactless_rounded,
                      onTap: _openPaySheet,
                    ),
                    _ActionCard(
                      color: isDark ? const Color(0xFF27272A) : Colors.white,
                      textColor: isDark ? Colors.white : const Color(0xFF0A0A0A),
                      title: 'Recibir pago',
                      subtitle: 'Pon el monto y cobra al instante →',
                      icon: Icons.contactless_rounded,
                      onTap: _openReceiveScreen,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Indicador del carrusel
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _Dot(active: _activeCard == 0),
                  const SizedBox(width: 6),
                  _Dot(active: _activeCard == 1),
                ],
              ),
              const SizedBox(height: 24),

              // Actividad reciente
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  'Actividad reciente',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 10),

              if (txs.isEmpty)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 28,
                  ),
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.receipt_long_outlined,
                        size: 32,
                        color: mutedText,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Aún no tienes movimientos',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: primaryText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Tus pagos y cobros aparecerán aquí.',
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 20),
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    children: List.generate(txs.length, (i) {
                      final tx = txs[i];
                      final isIncoming = tx.amount > 0;
                      return Column(
                        children: [
                          ListTile(
                            onTap: () => _openTxDetail(tx),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            leading: CircleAvatar(
                              radius: 21,
                              backgroundColor: isIncoming
                                  ? (isDark
                                        ? const Color(0xFF0D3321)
                                        : const Color(0xFFDCFCE7))
                                  : (isDark
                                        ? const Color(0xFF262B36)
                                        : const Color(0xFFF3F4F6)),
                              child: Icon(
                                tx.type == 'topup'
                                    ? Icons.account_balance_wallet_outlined
                                    : (isIncoming
                                          ? Icons.south_west_rounded
                                          : Icons.north_east_rounded),
                                size: 20,
                                color: isIncoming
                                    ? const Color(0xFF00C46B)
                                    : primaryText,
                              ),
                            ),
                            title: Text(
                              tx.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: primaryText,
                              ),
                            ),
                            subtitle: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _formatTxTime(tx.timestamp),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: mutedText,
                                    ),
                                  ),
                                ),
                                if (!tx.synced) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEF3C7),
                                      borderRadius: BorderRadius.circular(99),
                                    ),
                                    child: Text(
                                      tx.rejectionReason == null ? 'Pendiente' : 'Rechazado',
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFFB45309),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            trailing: Text(
                              '${isIncoming ? '+' : ''}\$${tx.amount.toStringAsFixed(2)}',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: isIncoming
                                    ? const Color(0xFF00C46B)
                                    : primaryText,
                              ),
                            ),
                          ),
                          if (i < txs.length - 1)
                            Divider(
                              height: 1,
                              indent: 68,
                              endIndent: 16,
                              color: subtleDivider,
                            ),
                        ],
                      );
                    }),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TapToPaySheet extends StatefulWidget {
  final WalletStore store;

  const _TapToPaySheet({required this.store});

  @override
  State<_TapToPaySheet> createState() => _TapToPaySheetState();
}

class _TapToPaySheetState extends State<_TapToPaySheet> {
  Map<String, dynamic>? _request;
  String? _error;

  @override
  void initState() {
    super.initState();
    _startListening();
  }

  @override
  void dispose() {
    NfcHceService.stopReader();
    super.dispose();
  }

  Future<void> _startListening() async {
    final account = widget.store.cedula ?? 'PAYER';
    final started = await NfcHceService.startReader(
      account: account,
      onTokenReceived: (raw) {
        try {
          final parsed = jsonDecode(raw) as Map<String, dynamic>;
          if (parsed['kind'] != 'cerca_payment_request') {
            if (mounted) {
              setState(
                () => _error =
                    'El otro teléfono no está solicitando un cobro Cerca.',
              );
            }
            return;
          }
          final amount = (parsed['amount'] as num?)?.toDouble() ?? 0;
          final toUser = (parsed['toUser'] as String?) ?? '';
          final toName = (parsed['toName'] as String?) ?? toUser;
          final concept = (parsed['concept'] as String?) ?? 'Pago Cerca';
          if (amount <= 0 || toUser.isEmpty) return;

          NfcHceService.stopReader();
          if (mounted) {
            setState(() {
              _error = amount > widget.store.balance
                  ? 'Saldo insuficiente (disponible: \$${widget.store.balance.toStringAsFixed(2)})'
                  : null;
              _request = {
                'toUser': toUser,
                'toName': toName,
                'amount': amount,
                'concept': concept,
              };
            });
          }
        } catch (_) {
          if (mounted) {
            setState(() => _error = 'No se pudo leer la solicitud de cobro.');
          }
        }
      },
      onError: (msg) {
        if (mounted) setState(() => _error = msg);
      },
    );
    if (!started && mounted) {
      setState(
        () => _error =
            'Activa NFC para pagar acercando el teléfono, o ingresa los datos manualmente.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textPrimary = isDark ? Colors.white : const Color(0xFF0A0A0A);
    final textMuted = isDark ? Colors.white60 : Colors.black54;

    if (_request != null) {
      final toName = _request!['toName'] as String;
      final amount = _request!['amount'] as double;
      final concept = _request!['concept'] as String;
      final canPay = amount <= widget.store.balance;

      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 30),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? Colors.white24 : Colors.black12,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: 18),
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: isDark ? Colors.white : const Color(0xFF0A0A0A),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_outline_rounded,
                size: 34,
                color: isDark ? const Color(0xFF0A0A0A) : Colors.white,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Le vas a pagar a $toName',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '\$${amount.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w900,
                color: textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '$concept · ¿Deseas continuar?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: textMuted),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFDC2626),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 22),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancelar'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isDark ? Colors.white : const Color(0xFF0A0A0A),
                      foregroundColor: isDark ? const Color(0xFF0A0A0A) : Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.fingerprint_rounded),
                    label: const Text(
                      'Sí, pagar con huella',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    onPressed: canPay
                        ? () => Navigator.of(context).pop(_request)
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 30),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: isDark ? Colors.white24 : Colors.black12,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          const SizedBox(height: 20),
          Container(
            width: 78,
            height: 78,
            decoration: BoxDecoration(
              color: isDark ? Colors.white : const Color(0xFF0A0A0A),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.contactless_rounded,
              size: 42,
              color: isDark ? const Color(0xFF0A0A0A) : Colors.white,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Acerca tu teléfono',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w900,
              color: textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Toca el teléfono de quien cobra para ver su nombre y el monto antes de confirmar con tu huella.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: textMuted),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 20),
          TextButton(
            onPressed: () => Navigator.of(context).pop({'manual': true}),
            child: Text(
              'Ingresar datos manualmente',
              style: TextStyle(color: textMuted, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaySheet extends StatefulWidget {
  final WalletStore store;

  const _PaySheet({required this.store});

  @override
  State<_PaySheet> createState() => _PaySheetState();
}

class _PaySheetState extends State<_PaySheet> {
  final TextEditingController _recipientController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _conceptController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _recipientController.dispose();
    _amountController.dispose();
    _conceptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, 16, 24, 24 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.black12,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Realizar pago',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          Text(
            'Saldo disponible: \$${widget.store.balance.toStringAsFixed(2)}',
            style: const TextStyle(color: Colors.black54, fontSize: 13),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _amountController,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
            decoration: InputDecoration(
              prefixText: '\$ ',
              prefixStyle: const TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w900,
                color: Color(0xFF0A0A0A),
              ),
              hintText: '0.00',
              filled: true,
              fillColor: const Color(0xFFF5F6F8),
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
                backgroundColor: const Color(0xFFF5F6F8),
                side: BorderSide.none,
                shape: const StadiumBorder(),
                label: Text(
                  '\$$val',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onPressed: () {
                  _amountController.text = val.toStringAsFixed(2);
                  setState(() => _error = null);
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _recipientController,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Cédula de quien recibe',
              hintText: 'Ej. V-12.345.678',
              filled: true,
              fillColor: Color(0xFFF5F6F8),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _conceptController,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Concepto (opcional)',
              hintText: 'Ej. Café, Pasaje, Almuerzo',
              filled: true,
              fillColor: const Color(0xFFF5F6F8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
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
                backgroundColor: const Color(0xFF0A0A0A),
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              icon: const Icon(Icons.fingerprint_rounded),
              label: const Text(
                'Confirmar y firmar pago',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              onPressed: _confirmPayment,
            ),
          ),
        ],
      ),
    );
  }

  void _confirmPayment() {
    final amount = double.tryParse(
      _amountController.text.trim().replaceAll(',', '.'),
    );
    if (amount == null || !amount.isFinite || amount < 0.01) {
      setState(() => _error = 'Ingresa un monto válido mayor a \$0');
      return;
    }
    if (amount > widget.store.balance) {
      setState(() => _error = 'Saldo insuficiente para este pago');
      return;
    }
    final toUser = OfflinePaymentToken.normalizeAccount(
      _recipientController.text,
    );
    if (!OfflinePaymentToken.isValidAccount(toUser) ||
        toUser == widget.store.cedula) {
      setState(() => _error = 'Ingresa la cédula de otra cuenta Cerca');
      return;
    }
    Navigator.of(context).pop({
      'toUser': toUser,
      'amount': amount,
      'concept': _conceptController.text.trim().isEmpty
          ? 'Pago Cerca'
          : _conceptController.text.trim(),
    });
  }
}

class _SyncBadge extends StatelessWidget {
  final bool isSyncing;
  final bool isOnline;
  final int pendingCount;
  final VoidCallback onTap;

  const _SyncBadge({
    required this.isSyncing,
    required this.isOnline,
    required this.pendingCount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color dotColor;
    final String label;
    if (isSyncing) {
      dotColor = isDark ? Colors.white : const Color(0xFF0A0A0A);
      label = 'Sincronizando';
    } else if (pendingCount > 0) {
      dotColor = const Color(0xFFD97706);
      label = '$pendingCount pend.';
    } else if (isOnline) {
      dotColor = const Color(0xFF00C46B);
      label = 'En línea';
    } else {
      dotColor = isDark ? Colors.white38 : Colors.black38;
      label = 'Sin conexión';
    }

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF161618) : Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isDark ? const Color(0xFF2E3440) : const Color(0xFFE5E7EB),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSyncing)
              const SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              )
            else
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : const Color(0xFF0A0A0A),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final Color color;
  final Color textColor;
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  const _ActionCard({
    required this.color,
    required this.textColor,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 16,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(icon, size: 40, color: textColor),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    color: textColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: textColor.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  final bool active;

  const _Dot({required this.active});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: active ? 22 : 6,
      height: 6,
      decoration: BoxDecoration(
        color: active
            ? (isDark ? Colors.white : const Color(0xFF0A0A0A))
            : (isDark ? Colors.white24 : Colors.black26),
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;

  const _DetailRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.black45, fontSize: 13),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
