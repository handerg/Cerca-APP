import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_updater.dart';
import '../services/cerca_api.dart';
import '../services/media_kyc_service.dart';
import '../services/wallet_store.dart';

class ProfileScreen extends StatefulWidget {
  final WalletStore store;

  const ProfileScreen({super.key, required this.store});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  static const _banks = [
    '',
    'Banesco',
    'Mercantil',
    'Banco de Venezuela',
    'BBVA Provincial',
    'BNC',
    'Bancamiga',
    'Banco Plaza',
    'Banco del Tesoro',
    'Exterior',
    'Otro',
  ];

  late String _selectedBank;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _accountCtrl;

  bool _savingBank = false;
  bool _uploadingPhoto = false;
  bool _verifyingKyc = false;
  bool _checkingUpdate = false;
  String _appVersionLabel = '—';

  @override
  void initState() {
    super.initState();
    _selectedBank = _banks.contains(widget.store.bankName)
        ? widget.store.bankName
        : (widget.store.bankName.isEmpty ? '' : 'Otro');
    _phoneCtrl = TextEditingController(text: widget.store.bankPhone);
    _accountCtrl = TextEditingController(text: widget.store.bankAccount);
    _loadAppVersion();
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _accountCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAppVersion() async {
    final info = await AppUpdater.getLocalAppInfo();
    if (!mounted || info == null) return;
    setState(() {
      _appVersionLabel = 'v${info['versionName']} (build ${info['versionCode']})';
    });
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

  Future<void> _pickAvatar() async {
    final isDark = widget.store.isDarkMode;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: isDark ? const Color(0xFF161618) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Foto de perfil',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Elegir de la galería'),
                onTap: () => Navigator.of(ctx).pop('gallery'),
              ),
              ListTile(
                leading: const Icon(Icons.camera_alt_outlined),
                title: const Text('Tomar una foto'),
                onTap: () => Navigator.of(ctx).pop('camera'),
              ),
              if (widget.store.avatarBase64 != null &&
                  widget.store.avatarBase64!.isNotEmpty)
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: Color(0xFFDC2626),
                  ),
                  title: const Text(
                    'Quitar foto',
                    style: TextStyle(color: Color(0xFFDC2626)),
                  ),
                  onTap: () => Navigator.of(ctx).pop('remove'),
                ),
            ],
          ),
        ),
      ),
    );

    if (choice == null || !mounted) return;
    setState(() => _uploadingPhoto = true);
    try {
      if (choice == 'remove') {
        await widget.store.updateProfile(newAvatarBase64: '');
        _snack('Foto de perfil eliminada');
      } else {
        final b64 = await MediaKycService.pickProfilePhoto(source: choice);
        if (b64 != null) {
          await widget.store.updateProfile(newAvatarBase64: b64);
          _snack('Foto de perfil actualizada');
        }
      }
    } on CercaApiException catch (e) {
      _snack(e.message, isError: true);
    } catch (e) {
      _snack('No se pudo actualizar la foto: $e', isError: true);
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  Future<void> _verifyCedulaNow() async {
    setState(() => _verifyingKyc = true);
    try {
      final scan = await MediaKycService.scanIdCard(source: 'camera');
      if (!mounted || scan == null) return;
      if (!scan.hasCedula) {
        _snack('No se pudo leer el número de cédula. Intenta con buena luz.', isError: true);
        return;
      }
      final accountDigits = (widget.store.cedula ?? '').replaceAll(RegExp(r'[^\d]'), '');
      if (accountDigits != scan.cedulaNumber) {
        _snack(
          'La cédula escaneada (${scan.cedulaNumber}) no coincide con tu cuenta ($accountDigits).',
          isError: true,
        );
        return;
      }
      await widget.store.updateProfile(
        newKycVerified: true,
        newKycDocumentName: scan.fullName.isNotEmpty ? scan.fullName : widget.store.name,
      );
      _snack('Identidad verificada correctamente');
    } on CercaApiException catch (e) {
      _snack(e.message, isError: true);
    } catch (e) {
      _snack('No se pudo verificar la cédula: $e', isError: true);
    } finally {
      if (mounted) setState(() => _verifyingKyc = false);
    }
  }

  Future<void> _saveBankData() async {
    setState(() => _savingBank = true);
    try {
      await widget.store.updateProfile(
        newBankName: _selectedBank,
        newBankPhone: _phoneCtrl.text.trim(),
        newBankAccount: _accountCtrl.text.replaceAll(RegExp(r'[^\d]'), ''),
      );
      _snack('Datos bancarios guardados');
    } on CercaApiException catch (e) {
      _snack(e.message, isError: true);
    } catch (e) {
      _snack('No se pudieron guardar los datos: $e', isError: true);
    } finally {
      if (mounted) setState(() => _savingBank = false);
    }
  }

  Future<void> _openChangePinDialog() async {
    final currentCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? dialogErr;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Cambiar PIN de acceso'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: currentCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'PIN actual'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: newCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Nuevo PIN (4+ dígitos)'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Confirmar nuevo PIN'),
              ),
              if (dialogErr != null) ...[
                const SizedBox(height: 10),
                Text(
                  dialogErr!,
                  style: const TextStyle(color: Color(0xFFDC2626), fontSize: 12),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (newCtrl.text.trim().length < 4) {
                        setDialogState(() => dialogErr = 'El PIN debe tener 4+ dígitos');
                        return;
                      }
                      if (newCtrl.text.trim() != confirmCtrl.text.trim()) {
                        setDialogState(() => dialogErr = 'Los PIN no coinciden');
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        dialogErr = null;
                      });
                      try {
                        await widget.store.changePin(
                          currentPin: currentCtrl.text,
                          newPin: newCtrl.text,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        _snack('PIN actualizado correctamente');
                      } on CercaApiException catch (e) {
                        setDialogState(() {
                          saving = false;
                          dialogErr = e.message;
                        });
                      } catch (e) {
                        setDialogState(() {
                          saving = false;
                          dialogErr = 'Error: $e';
                        });
                      }
                    },
              child: const Text('Guardar'),
            ),
          ],
        ),
      ),
    );
    currentCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _checkUpdatesNow() async {
    setState(() => _checkingUpdate = true);
    try {
      final update = await AppUpdater.checkForUpdate(widget.store.serverUrl);
      if (!mounted) return;
      if (update != null) {
        await AppUpdater.showUpdateDialog(context, update);
      } else {
        _snack('Ya tienes la versión más reciente ($_appVersionLabel)');
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final store = widget.store;
        final isDark = store.isDarkMode;
        final bg = isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF6F6F7);
        final cardBg = isDark ? const Color(0xFF161618) : Colors.white;
        final inputBg = isDark ? const Color(0xFF222226) : const Color(0xFFF4F4F5);
        final primaryText = isDark ? Colors.white : const Color(0xFF0A0A0A);
        final mutedText = isDark ? Colors.white60 : Colors.black54;

        final avatarBytes =
            (store.avatarBase64 != null && store.avatarBase64!.isNotEmpty)
                ? base64Decode(store.avatarBase64!)
                : null;

        return Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            backgroundColor: bg,
            elevation: 0,
            title: Text(
              'Mi perfil',
              style: TextStyle(fontWeight: FontWeight.w900, color: primaryText),
            ),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
            children: [
              // ================= IDENTIDAD Y FOTO =================
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: _uploadingPhoto ? null : _pickAvatar,
                      child: Stack(
                        alignment: Alignment.bottomRight,
                        children: [
                          CircleAvatar(
                            radius: 46,
                            backgroundColor: isDark
                                ? Colors.white
                                : const Color(0xFF0A0A0A),
                            backgroundImage: avatarBytes != null
                                ? MemoryImage(avatarBytes)
                                : null,
                            child: avatarBytes == null
                                ? Text(
                                    store.initials,
                                    style: TextStyle(
                                      color: isDark
                                          ? const Color(0xFF0A0A0A)
                                          : Colors.white,
                                      fontSize: 28,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  )
                                : null,
                          ),
                          Container(
                            padding: const EdgeInsets.all(7),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white
                                  : const Color(0xFF0A0A0A),
                              shape: BoxShape.circle,
                              border: Border.all(color: cardBg, width: 2.5),
                            ),
                            child: _uploadingPhoto
                                ? SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: isDark
                                          ? const Color(0xFF0A0A0A)
                                          : Colors.white,
                                    ),
                                  )
                                : Icon(
                                    Icons.camera_alt_rounded,
                                    size: 15,
                                    color: isDark
                                        ? const Color(0xFF0A0A0A)
                                        : Colors.white,
                                  ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      store.name ?? '',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: primaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (store.cedula ?? '').replaceAll('.', ''),
                      style: TextStyle(fontSize: 13, color: mutedText),
                    ),
                    const SizedBox(height: 12),
                    if (store.kycVerified)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF16A34A).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.verified_rounded,
                              size: 16,
                              color: Color(0xFF16A34A),
                            ),
                            SizedBox(width: 6),
                            Text(
                              'Cédula verificada',
                              style: TextStyle(
                                color: Color(0xFF16A34A),
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: _verifyingKyc ? null : _verifyCedulaNow,
                        icon: _verifyingKyc
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.document_scanner_outlined, size: 18),
                        label: Text(
                          _verifyingKyc
                              ? 'Verificando...'
                              : 'Verificar identidad con foto de cédula',
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // ================= DATOS BANCARIOS =================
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
                      'Datos para retiros y recargas',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: primaryText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tu cuenta bancaria o Pago Móvil para recibir retiros y validar recargas.',
                      style: TextStyle(fontSize: 12.5, color: mutedText),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      initialValue: _selectedBank,
                      dropdownColor: cardBg,
                      style: TextStyle(color: primaryText, fontSize: 14),
                      decoration: InputDecoration(
                        labelText: 'Banco',
                        filled: true,
                        fillColor: inputBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      items: _banks
                          .map(
                            (b) => DropdownMenuItem(
                              value: b,
                              child: Text(b.isEmpty ? 'Seleccionar banco' : b),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setState(() => _selectedBank = v ?? ''),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _phoneCtrl,
                      keyboardType: TextInputType.phone,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(11),
                      ],
                      style: TextStyle(color: primaryText),
                      decoration: InputDecoration(
                        labelText: 'Teléfono Pago Móvil',
                        hintText: 'Ej. 04141234567',
                        filled: true,
                        fillColor: inputBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _accountCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(20),
                      ],
                      style: TextStyle(color: primaryText),
                      decoration: InputDecoration(
                        labelText: 'Número de cuenta (opcional, 20 dígitos)',
                        hintText: '0134...',
                        filled: true,
                        fillColor: inputBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 48,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              isDark ? Colors.white : const Color(0xFF0A0A0A),
                          foregroundColor:
                              isDark ? const Color(0xFF0A0A0A) : Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _savingBank ? null : _saveBankData,
                        child: Text(
                          _savingBank ? 'Guardando...' : 'Guardar datos bancarios',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // ================= MANTENIMIENTO =================
              Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                      child: Text(
                        'Mantenimiento y seguridad',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: primaryText,
                        ),
                      ),
                    ),
                    ListTile(
                      leading: Icon(Icons.lock_reset_rounded, color: primaryText),
                      title: Text(
                        'Cambiar PIN de acceso',
                        style: TextStyle(fontWeight: FontWeight.w600, color: primaryText),
                      ),
                      trailing: Icon(Icons.chevron_right_rounded, color: mutedText),
                      onTap: _openChangePinDialog,
                    ),
                    ListTile(
                      leading: Icon(Icons.sync_rounded, color: primaryText),
                      title: Text(
                        'Sincronizar saldo ahora',
                        style: TextStyle(fontWeight: FontWeight.w600, color: primaryText),
                      ),
                      subtitle: Text(
                        store.isOnline ? 'Conectado' : 'Sin conexión',
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                      onTap: () async {
                        final ok = await store.syncWithServer(silent: false);
                        _snack(
                          ok
                              ? 'Saldo sincronizado correctamente'
                              : (store.lastSyncError ?? 'No se pudo sincronizar'),
                          isError: !ok,
                        );
                      },
                    ),
                    ListTile(
                      leading: Icon(Icons.cleaning_services_outlined, color: primaryText),
                      title: Text(
                        'Limpiar caché de movimientos',
                        style: TextStyle(fontWeight: FontWeight.w600, color: primaryText),
                      ),
                      subtitle: Text(
                        'Vuelve a descargar tu historial limpio desde el servidor',
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                      onTap: () async {
                        await store.clearSyncedCache();
                        _snack('Caché limpiado y actualizado');
                      },
                    ),
                    ListTile(
                      leading: Icon(Icons.system_update_outlined, color: primaryText),
                      title: Text(
                        'Buscar actualizaciones',
                        style: TextStyle(fontWeight: FontWeight.w600, color: primaryText),
                      ),
                      subtitle: Text(
                        _appVersionLabel,
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                      trailing: _checkingUpdate
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(Icons.chevron_right_rounded, color: mutedText),
                      onTap: _checkingUpdate ? null : _checkUpdatesNow,
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.logout_rounded,
                        color: Color(0xFFDC2626),
                      ),
                      title: const Text(
                        'Cerrar sesión',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFDC2626),
                        ),
                      ),
                      onTap: () async {
                        Navigator.of(context).pop();
                        await store.logout();
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
