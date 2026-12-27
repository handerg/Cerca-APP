import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/cerca_api.dart';
import '../services/media_kyc_service.dart';
import '../services/wallet_store.dart';

class AuthScreen extends StatefulWidget {
  final WalletStore store;

  const AuthScreen({super.key, required this.store});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _cedulaNumCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  String _docPrefix = 'V';
  bool _isRegister = false;
  bool _loading = false;
  bool _scanningId = false;
  bool _obscurePin = true;
  String? _error;

  // Datos corroborados desde la foto de la cédula laminada
  String? _scannedCedulaNumber;
  String? _scannedFullName;
  bool _idVerified = false;
  String? _scanFeedback;

  @override
  void dispose() {
    _cedulaNumCtrl.dispose();
    _nameCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  String get _formattedCedula {
    final digits = _cedulaNumCtrl.text.replaceAll(RegExp(r'[^\d]'), '');
    return '$_docPrefix-$digits';
  }

  Future<void> _scanIdCard({required String source}) async {
    setState(() {
      _scanningId = true;
      _error = null;
      _scanFeedback = null;
    });

    try {
      final result = await MediaKycService.scanIdCard(source: source);
      if (!mounted) return;
      if (result == null) {
        setState(() => _scanningId = false);
        return;
      }

      if (!result.hasCedula) {
        setState(() {
          _scanningId = false;
          _idVerified = false;
          _error =
              'No se pudo leer el número de cédula con claridad. Intenta con mejor luz y enfoque.';
        });
        return;
      }

      final typedDigits = _cedulaNumCtrl.text.replaceAll(RegExp(r'[^\d]'), '');
      final typedName = _nameCtrl.text.trim();

      // Si el usuario ya había escrito una cédula diferente, avisar discrepancia
      if (typedDigits.isNotEmpty && typedDigits != result.cedulaNumber) {
        setState(() {
          _scanningId = false;
          _idVerified = false;
          _error =
              'La cédula escaneada (${result.cedulaPrefix}-${result.cedulaNumber}) no coincide con la que escribiste ($typedDigits).';
        });
        return;
      }

      // Si escribió nombre y el OCR leyó nombre, corroborar coincidencia
      if (typedName.isNotEmpty &&
          result.fullName.isNotEmpty &&
          !MediaKycService.namesMatch(typedName, result.fullName)) {
        setState(() {
          _scanningId = false;
          _idVerified = false;
          _error =
              'El nombre escrito no coincide con la cédula escaneada (${result.fullName}).';
        });
        return;
      }

      setState(() {
        _docPrefix = result.cedulaPrefix;
        _cedulaNumCtrl.text = result.cedulaNumber;
        if (typedName.isEmpty && result.fullName.isNotEmpty) {
          _nameCtrl.text = result.fullName;
        }
        _scannedCedulaNumber = result.cedulaNumber;
        _scannedFullName =
            result.fullName.isNotEmpty ? result.fullName : _nameCtrl.text.trim();
        _idVerified = true;
        _scanFeedback = result.fullName.isNotEmpty
            ? 'Cédula verificada: ${result.cedulaPrefix}-${result.cedulaNumber} · ${result.fullName}'
            : 'Cédula verificada: ${result.cedulaPrefix}-${result.cedulaNumber}';
        _scanningId = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanningId = false;
        _error = 'Error leyendo la cédula: $e';
      });
    }
  }

  Future<void> _showScanSourcePicker() async {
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
                'Verificar cédula laminada',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              const Text(
                'Toma una foto nítida de frente a tu cédula para extraer y corroborar tus datos automáticamente.',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 16),
              ListTile(
                leading: const Icon(Icons.camera_alt_rounded),
                title: const Text(
                  'Tomar foto con la cámara',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => Navigator.of(ctx).pop('camera'),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text(
                  'Elegir foto de la galería',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () => Navigator.of(ctx).pop('gallery'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice != null && mounted) {
      await _scanIdCard(source: choice);
    }
  }

  Future<void> _submit() async {
    final digits = _cedulaNumCtrl.text.replaceAll(RegExp(r'[^\d]'), '');
    final name = _nameCtrl.text.trim();
    final pin = _pinCtrl.text.trim();

    if (digits.length < 6 || digits.length > 10) {
      setState(() => _error = 'Ingresa un número de cédula válido (solo números)');
      return;
    }
    if (_isRegister && name.length < 3) {
      setState(() => _error = 'Ingresa tu nombre y apellido');
      return;
    }
    if (pin.length < 4) {
      setState(() => _error = 'El PIN debe tener al menos 4 dígitos');
      return;
    }

    // Si escaneó la cédula, corroborar que no haya alterado los datos luego
    var verifiedForSubmit = false;
    if (_isRegister && _idVerified && _scannedCedulaNumber != null) {
      if (digits != _scannedCedulaNumber) {
        setState(
          () => _error =
              'La cédula escrita no coincide con la foto escaneada ($_scannedCedulaNumber).',
        );
        return;
      }
      if (_scannedFullName != null &&
          _scannedFullName!.isNotEmpty &&
          !MediaKycService.namesMatch(name, _scannedFullName!)) {
        setState(
          () => _error =
              'El nombre escrito no coincide con la cédula escaneada ($_scannedFullName).',
        );
        return;
      }
      verifiedForSubmit = true;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      if (_isRegister) {
        await widget.store.register(
          cedulaInput: _formattedCedula,
          nameInput: name,
          pin: pin,
          kycVerified: verifiedForSubmit,
          kycDocumentName: _scannedFullName,
        );
      } else {
        await widget.store.login(
          cedulaInput: _formattedCedula,
          pin: pin,
        );
      }
    } on CercaApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Error inesperado: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.store.isDarkMode;
    final bg = isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF6F6F7);
    final cardBg = isDark ? const Color(0xFF161618) : Colors.white;
    final inputBg = isDark ? const Color(0xFF222226) : const Color(0xFFF4F4F5);
    final primaryText = isDark ? Colors.white : const Color(0xFF0A0A0A);
    final mutedText = isDark ? Colors.white60 : Colors.black54;

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),

              // Logo e identidad
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: Image.asset(
                    'assets/icon/cerca_icon.png',
                    width: 78,
                    height: 78,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Cerca',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.6,
                  color: primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Pagos cercanos, incluso sin internet',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: mutedText,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 26),

              // Selector Iniciar sesión / Crear cuenta
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: inputBg,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _TabPill(
                        label: 'Iniciar sesión',
                        selected: !_isRegister,
                        isDark: isDark,
                        onTap: () => setState(() {
                          _isRegister = false;
                          _error = null;
                        }),
                      ),
                    ),
                    Expanded(
                      child: _TabPill(
                        label: 'Crear cuenta',
                        selected: _isRegister,
                        isDark: isDark,
                        onTap: () => setState(() {
                          _isRegister = true;
                          _error = null;
                        }),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // Tarjeta de formulario
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_isRegister) ...[
                      // Botón de escaneo de cédula laminada
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            vertical: 14,
                            horizontal: 14,
                          ),
                          side: BorderSide(
                            color: _idVerified
                                ? const Color(0xFF16A34A)
                                : (isDark ? Colors.white24 : Colors.black26),
                            width: _idVerified ? 1.5 : 1,
                          ),
                          backgroundColor: _idVerified
                              ? const Color(0xFF16A34A).withValues(alpha: 0.08)
                              : Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _scanningId ? null : _showScanSourcePicker,
                        icon: _scanningId
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : Icon(
                                _idVerified
                                    ? Icons.verified_rounded
                                    : Icons.document_scanner_outlined,
                                color: _idVerified
                                    ? const Color(0xFF16A34A)
                                    : primaryText,
                              ),
                        label: Text(
                          _scanningId
                              ? 'Leyendo cédula...'
                              : (_idVerified
                                  ? 'Cédula verificada · Volver a escanear'
                                  : 'Escanear cédula laminada (foto)'),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: _idVerified
                                ? const Color(0xFF16A34A)
                                : primaryText,
                          ),
                        ),
                      ),
                      if (_scanFeedback != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _scanFeedback!,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF16A34A),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                    ],

                    // Campo de cédula: Prefijo V/E/J + solo números (sin puntos ni guiones)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          height: 56,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: inputBg,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: _docPrefix,
                              dropdownColor: cardBg,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: primaryText,
                              ),
                              items: const [
                                DropdownMenuItem(value: 'V', child: Text('V')),
                                DropdownMenuItem(value: 'E', child: Text('E')),
                                DropdownMenuItem(value: 'J', child: Text('J')),
                              ],
                              onChanged: (v) {
                                if (v != null) setState(() => _docPrefix = v);
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _cedulaNumCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(10),
                            ],
                            style: TextStyle(
                              color: primaryText,
                              fontWeight: FontWeight.w700,
                            ),
                            decoration: _inputDeco(
                              label: 'Número de cédula',
                              hint: 'Ej. 25123456',
                              inputBg: inputBg,
                              primaryText: primaryText,
                              mutedText: mutedText,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_isRegister) ...[
                      const SizedBox(height: 14),
                      TextField(
                        controller: _nameCtrl,
                        textCapitalization: TextCapitalization.words,
                        style: TextStyle(color: primaryText),
                        decoration: _inputDeco(
                          label: 'Nombre y apellido',
                          hint: 'Ej. María Pérez',
                          icon: Icons.person_outline_rounded,
                          inputBg: inputBg,
                          primaryText: primaryText,
                          mutedText: mutedText,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextField(
                      controller: _pinCtrl,
                      obscureText: _obscurePin,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(8),
                      ],
                      style: TextStyle(color: primaryText),
                      onSubmitted: (_) => _submit(),
                      decoration: _inputDeco(
                        label: 'PIN de acceso (4+ dígitos)',
                        hint: '••••',
                        icon: Icons.lock_outline_rounded,
                        inputBg: inputBg,
                        primaryText: primaryText,
                        mutedText: mutedText,
                        suffix: IconButton(
                          icon: Icon(
                            _obscurePin
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            size: 20,
                            color: mutedText,
                          ),
                          onPressed: () =>
                              setState(() => _obscurePin = !_obscurePin),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFDC2626).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: Color(0xFFDC2626),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    SizedBox(
                      height: 54,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              isDark ? Colors.white : const Color(0xFF0A0A0A),
                          foregroundColor:
                              isDark ? const Color(0xFF0A0A0A) : Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        onPressed: _loading ? null : _submit,
                        child: _loading
                            ? SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: isDark
                                      ? const Color(0xFF0A0A0A)
                                      : Colors.white,
                                ),
                              )
                            : Text(
                                _isRegister
                                    ? 'Crear mi cuenta'
                                    : 'Entrar a Cerca',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDeco({
    required String label,
    required String hint,
    required Color inputBg,
    required Color primaryText,
    required Color mutedText,
    IconData? icon,
    Widget? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: icon != null ? Icon(icon, size: 20, color: mutedText) : null,
      suffixIcon: suffix,
      filled: true,
      fillColor: inputBg,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: primaryText, width: 1.5),
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDark;
  final VoidCallback onTap;

  const _TabPill({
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
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? const Color(0xFF0A0A0A) : Colors.white)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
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
