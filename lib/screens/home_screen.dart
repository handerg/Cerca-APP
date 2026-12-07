import 'dart:convert';

import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../sdk/cerca_sdk.dart';
import '../services/nfc_hce_service.dart';
import '../services/wallet_store.dart';
import 'receive_screen.dart';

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
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => _PaySheet(store: widget.store),
    );

    if (result == null || !mounted) return;
    await _authenticateAndSignPayment(
      amount: result['amount'] as double,
      concept: result['concept'] as String,
    );
  }

  Future<void> _authenticateAndSignPayment({
    required double amount,
    required String concept,
  }) async {
    bool authenticated = false;
    try {
      final canCheck =
          await _auth.canCheckBiometrics || await _auth.isDeviceSupported();
      if (canCheck) {
        authenticated = await _auth.authenticate(
          localizedReason:
              'Confirma el pago de \$${amount.toStringAsFixed(2)} ($concept)',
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

    final token = await widget.store.prepareOutgoingPayment(
      amount: amount,
      concept: concept,
    );

    if (!mounted) return;
    await _showSignedTokenSheet(token);
  }

  Future<void> _showSignedTokenSheet(OfflinePaymentToken token) async {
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

    bool sheetOpen = true;
    bool committed = false;

    final started = await NfcHceService.startEmulation(
      payload: encoded,
      onDelivered: () async {
        if (!committed) {
          committed = true;
          await widget.store.commitOutgoingPayment(token);
        }
        if (sheetOpen && mounted) {
          Navigator.of(context).pop();
          _showMsg('¡Pago entregado por NFC!');
        }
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

    if (!mounted) {
      await NfcHceService.stopEmulation();
      return;
    }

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
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0xFFFFE600)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.contactless_rounded,
                    size: 18,
                    color: Color(0xFF111111),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Acerca tu teléfono al teléfono que cobra',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF111111),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'El saldo solo se descontará cuando el otro teléfono reciba el pago por NFC.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.black54),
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

    if (!committed && mounted) {
      _showMsg('Pago cancelado · No se descontó saldo');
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
    final urlCtrl = TextEditingController(text: widget.store.serverUrl);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
        return Padding(
          padding: EdgeInsets.fromLTRB(24, 18, 24, 28 + bottomInset),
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
              Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: const Color(0xFF111111),
                    child: Text(
                      widget.store.initials,
                      style: const TextStyle(
                        color: Color(0xFFFFE600),
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.store.name ?? '',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          widget.store.cedula ?? '',
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const Text(
                'Servidor de sincronización',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: urlCtrl,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  hintText: 'http://192.168.1.7:3000',
                  filled: true,
                  fillColor: const Color(0xFFF5F6F8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF111111),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: () async {
                        await widget.store.setServerUrl(urlCtrl.text);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        await _manualSync();
                      },
                      child: const Text(
                        'Guardar y sincronizar',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFFDC2626),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text(
                  'Cerrar sesión',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  await widget.store.logout();
                },
              ),
            ],
          ),
        );
      },
    );
    urlCtrl.dispose();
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
                    : const Color(0xFF111111),
              ),
            ),
            const SizedBox(height: 18),
            _DetailRow('Referencia', tx.txId),
            if (tx.subtitle.isNotEmpty) _DetailRow('Detalle', tx.subtitle),
            _DetailRow('Fecha', dateStr),
            _DetailRow(
              'Estado',
              tx.synced
                  ? 'Sincronizado en servidor'
                  : 'Pendiente de sincronizar',
            ),
            _DetailRow('Seguridad', 'Verificado con Ed25519'),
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
            : const Color(0xFF111111),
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

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6F8),
      body: SafeArea(
        child: RefreshIndicator(
          color: const Color(0xFF111111),
          backgroundColor: const Color(0xFFFFE600),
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
                            backgroundColor: const Color(0xFF111111),
                            child: Text(
                              store.initials,
                              style: const TextStyle(
                                color: Color(0xFFFFE600),
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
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
                  color: Colors.white,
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
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF111111),
                              ),
                            ),
                            Text(
                              store.cedula ?? '',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.black45,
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
                            color: Colors.black54,
                          ),
                          onPressed: () =>
                              setState(() => _hideBalance = !_hideBalance),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Saldo disponible',
                      style: TextStyle(fontSize: 13, color: Colors.black45),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _hideBalance
                          ? '••••••'
                          : '\$ ${store.balance.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 38,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -1.0,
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
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.black45,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // Carrusel Pagar / Recibir
              SizedBox(
                height: 196,
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (i) => setState(() => _activeCard = i),
                  children: [
                    _ActionCard(
                      color: const Color(0xFFFFE600),
                      textColor: const Color(0xFF111111),
                      title: 'Pagar',
                      subtitle: 'Ingresa el monto y paga sin internet →',
                      icon: Icons.contactless_rounded,
                      onTap: _openPaySheet,
                    ),
                    _ActionCard(
                      color: const Color(0xFF111111),
                      textColor: Colors.white,
                      title: 'Recibir pago',
                      subtitle: 'Acerca tu teléfono para cobrar →',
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
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: const Column(
                    children: [
                      Icon(
                        Icons.receipt_long_outlined,
                        size: 32,
                        color: Colors.black26,
                      ),
                      SizedBox(height: 8),
                      Text(
                        'Aún no tienes movimientos',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Colors.black54,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Tus pagos y cobros aparecerán aquí.',
                        style: TextStyle(fontSize: 12, color: Colors.black38),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 20),
                  decoration: BoxDecoration(
                    color: Colors.white,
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
                                  ? const Color(0xFFDCFCE7)
                                  : const Color(0xFFF3F4F6),
                              child: Icon(
                                tx.type == 'topup'
                                    ? Icons.account_balance_wallet_outlined
                                    : (isIncoming
                                          ? Icons.south_west_rounded
                                          : Icons.north_east_rounded),
                                size: 20,
                                color: isIncoming
                                    ? const Color(0xFF00C46B)
                                    : const Color(0xFF111111),
                              ),
                            ),
                            title: Text(
                              tx.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _formatTxTime(tx.timestamp),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.black45,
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
                                    child: const Text(
                                      'Pendiente',
                                      style: TextStyle(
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
                                    : const Color(0xFF111111),
                              ),
                            ),
                          ),
                          if (i < txs.length - 1)
                            const Divider(
                              height: 1,
                              indent: 68,
                              endIndent: 16,
                              color: Color(0xFFF1F2F4),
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

class _PaySheet extends StatefulWidget {
  final WalletStore store;

  const _PaySheet({required this.store});

  @override
  State<_PaySheet> createState() => _PaySheetState();
}

class _PaySheetState extends State<_PaySheet> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _conceptController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _amountController.dispose();
    _conceptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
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
                color: Color(0xFF111111),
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
                backgroundColor: const Color(0xFFFFE600),
                foregroundColor: const Color(0xFF111111),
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
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Ingresa un monto válido mayor a \$0');
      return;
    }
    if (amount > widget.store.balance) {
      setState(() => _error = 'Saldo insuficiente para este pago');
      return;
    }
    Navigator.of(context).pop({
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
    final Color dotColor;
    final String label;
    if (isSyncing) {
      dotColor = const Color(0xFF111111);
      label = 'Sincronizando';
    } else if (pendingCount > 0) {
      dotColor = const Color(0xFFD97706);
      label = '$pendingCount pend.';
    } else if (isOnline) {
      dotColor = const Color(0xFF00C46B);
      label = 'En línea';
    } else {
      dotColor = Colors.black38;
      label = 'Sin conexión';
    }

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0xFFE5E7EB)),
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
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Color(0xFF111111),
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
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: active ? 22 : 6,
      height: 6,
      decoration: BoxDecoration(
        color: active ? const Color(0xFF111111) : Colors.black26,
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
