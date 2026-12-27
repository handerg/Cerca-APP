import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/cerca_api.dart';
import '../services/wallet_store.dart';
import 'profile_screen.dart';

class RequestsScreen extends StatefulWidget {
  final WalletStore store;
  final String initialType; // 'topup' | 'withdraw'

  const RequestsScreen({
    super.key,
    required this.store,
    this.initialType = 'topup',
  });

  @override
  State<RequestsScreen> createState() => _RequestsScreenState();
}

class _RequestsScreenState extends State<RequestsScreen> {
  late String _type;
  final _amountCtrl = TextEditingController();
  final _refCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  bool _submitting = false;
  bool _loadingList = true;
  List<Map<String, dynamic>> _requests = [];

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _loadRequests();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _refCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRequests() async {
    final token = widget.store.authToken;
    if (token == null) return;
    setState(() => _loadingList = true);
    try {
      final list = await widget.store.api.getRequests(
        baseUrl: widget.store.serverUrl,
        token: token,
      );
      if (mounted) {
        setState(() {
          _requests = list;
          _loadingList = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingList = false);
    }
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError
            ? const Color(0xFFDC2626)
            : const Color(0xFF0A0A0A),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _submit() async {
    final token = widget.store.authToken;
    if (token == null) return;
    final amount = double.tryParse(
      _amountCtrl.text.trim().replaceAll(',', '.'),
    );
    if (amount == null || amount <= 0) {
      _snack('Ingresa un monto válido mayor a \$0', isError: true);
      return;
    }
    if (_type == 'topup' && _refCtrl.text.trim().length < 3) {
      _snack('Ingresa el número de referencia de tu pago', isError: true);
      return;
    }
    if (_type == 'withdraw') {
      if (amount > widget.store.balance) {
        _snack('Saldo insuficiente para este retiro', isError: true);
        return;
      }
      if (widget.store.bankName.isEmpty ||
          (widget.store.bankPhone.isEmpty && widget.store.bankAccount.isEmpty)) {
        _snack('Configura primero tus datos bancarios en Mi perfil', isError: true);
        return;
      }
    }

    setState(() => _submitting = true);
    try {
      await widget.store.api.createRequest(
        baseUrl: widget.store.serverUrl,
        token: token,
        type: _type,
        amount: amount,
        reference: _refCtrl.text,
        bank: widget.store.bankName,
        phone: widget.store.bankPhone,
        accountNumber: widget.store.bankAccount,
        note: _noteCtrl.text,
      );
      HapticFeedback.mediumImpact();
      _amountCtrl.clear();
      _refCtrl.clear();
      _noteCtrl.clear();
      _snack(
        _type == 'topup'
            ? 'Solicitud de recarga enviada. En revisión.'
            : 'Solicitud de retiro enviada. En revisión.',
      );
      await _loadRequests();
    } on CercaApiException catch (e) {
      _snack(e.message, isError: true);
    } catch (e) {
      _snack('No se pudo enviar la solicitud: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final isDark = store.isDarkMode;
    final bg = isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF6F6F7);
    final cardBg = isDark ? const Color(0xFF161618) : Colors.white;
    final inputBg = isDark ? const Color(0xFF222226) : const Color(0xFFF4F4F5);
    final primaryText = isDark ? Colors.white : const Color(0xFF0A0A0A);
    final mutedText = isDark ? Colors.white60 : Colors.black54;

    final isTopup = _type == 'topup';
    final hasBank = store.bankName.isNotEmpty &&
        (store.bankPhone.isNotEmpty || store.bankAccount.isNotEmpty);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        title: Text(
          'Recargas y retiros',
          style: TextStyle(fontWeight: FontWeight.w900, color: primaryText),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadRequests,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
          children: [
            // Selector Recargar / Retirar
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: inputBg,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _ModeTab(
                      label: 'Recargar saldo',
                      selected: isTopup,
                      isDark: isDark,
                      onTap: () => setState(() => _type = 'topup'),
                    ),
                  ),
                  Expanded(
                    child: _ModeTab(
                      label: 'Retirar a banco',
                      selected: !isTopup,
                      isDark: isDark,
                      onTap: () => setState(() => _type = 'withdraw'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Formulario
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    isTopup ? 'Reportar recarga' : 'Solicitar retiro',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: primaryText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isTopup
                        ? 'Indica el monto y referencia de tu Pago Móvil o transferencia para acreditar tu saldo.'
                        : 'Disponible para retirar: \$${store.balance.toStringAsFixed(2)}',
                    style: TextStyle(fontSize: 13, color: mutedText),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _amountCtrl,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: primaryText,
                    ),
                    decoration: InputDecoration(
                      prefixText: '\$ ',
                      prefixStyle: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w900,
                        color: primaryText,
                      ),
                      hintText: '0.00',
                      filled: true,
                      fillColor: inputBg,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (isTopup)
                    TextField(
                      controller: _refCtrl,
                      keyboardType: TextInputType.text,
                      style: TextStyle(color: primaryText),
                      decoration: InputDecoration(
                        labelText: 'Número de referencia',
                        hintText: 'Ej. 00482910',
                        filled: true,
                        fillColor: inputBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: inputBg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.account_balance_outlined, color: primaryText),
                          const SizedBox(width: 12),
                          Expanded(
                            child: hasBank
                                ? Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        store.bankName,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          color: primaryText,
                                        ),
                                      ),
                                      Text(
                                        store.bankPhone.isNotEmpty
                                            ? 'Pago Móvil: ${store.bankPhone}'
                                            : 'Cuenta: ${store.bankAccount}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: mutedText,
                                        ),
                                      ),
                                    ],
                                  )
                                : Text(
                                    'Aún no has guardado tus datos bancarios.',
                                    style: TextStyle(fontSize: 13, color: mutedText),
                                  ),
                          ),
                          TextButton(
                            onPressed: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => ProfileScreen(store: store),
                                ),
                              );
                              if (mounted) setState(() {});
                            },
                            child: Text(hasBank ? 'Editar' : 'Configurar'),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _noteCtrl,
                    style: TextStyle(color: primaryText),
                    decoration: InputDecoration(
                      labelText: 'Nota (opcional)',
                      hintText: isTopup
                          ? 'Ej. Pago Móvil Banesco'
                          : 'Ej. Retiro del día',
                      filled: true,
                      fillColor: inputBg,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor:
                            isDark ? Colors.white : const Color(0xFF0A0A0A),
                        foregroundColor:
                            isDark ? const Color(0xFF0A0A0A) : Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15),
                        ),
                      ),
                      onPressed: _submitting ? null : _submit,
                      child: Text(
                        _submitting
                            ? 'Enviando...'
                            : (isTopup
                                ? 'Enviar solicitud de recarga'
                                : 'Solicitar retiro'),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),

            // Historial de solicitudes
            Text(
              'Mis solicitudes',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: primaryText,
              ),
            ),
            const SizedBox(height: 10),
            if (_loadingList)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (_requests.isEmpty)
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Todavía no has enviado solicitudes de recarga o retiro.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: mutedText, fontSize: 13),
                ),
              )
            else
              Container(
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  children: List.generate(_requests.length, (i) {
                    final r = _requests[i];
                    final isRec = r['type'] == 'topup';
                    final status = (r['status'] as String?) ?? 'pending';
                    final amount = (r['amount'] as num?)?.toDouble() ?? 0;
                    final Color badgeBg;
                    final Color badgeFg;
                    final String badgeTxt;
                    if (status == 'approved') {
                      badgeBg = const Color(0xFF16A34A).withValues(alpha: 0.14);
                      badgeFg = const Color(0xFF16A34A);
                      badgeTxt = 'Aprobada';
                    } else if (status == 'rejected') {
                      badgeBg = const Color(0xFFDC2626).withValues(alpha: 0.14);
                      badgeFg = const Color(0xFFDC2626);
                      badgeTxt = 'Rechazada';
                    } else {
                      badgeBg = const Color(0xFFD97706).withValues(alpha: 0.15);
                      badgeFg = const Color(0xFFD97706);
                      badgeTxt = 'Pendiente';
                    }
                    return ListTile(
                      title: Text(
                        '${isRec ? 'Recarga' : 'Retiro'} · \$${amount.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: primaryText,
                        ),
                      ),
                      subtitle: Text(
                        isRec
                            ? 'Ref: ${r['reference'] ?? '—'}'
                            : '${r['bank'] ?? ''} ${r['phone'] ?? ''}',
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: badgeBg,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          badgeTxt,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: badgeFg,
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ModeTab extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDark;
  final VoidCallback onTap;

  const _ModeTab({
    required this.label,
    required this.selected,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? const Color(0xFF0A0A0A) : Colors.white)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: selected
                ? (isDark ? Colors.white : const Color(0xFF0A0A0A))
                : (isDark ? Colors.white54 : Colors.black45),
          ),
        ),
      ),
    );
  }
}
