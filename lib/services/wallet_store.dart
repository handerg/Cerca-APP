import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../sdk/cerca_sdk.dart';
import 'cerca_api.dart';

class WalletTransaction {
  final String txId;
  final String title;
  final String subtitle;
  final double amount;
  final int timestamp;
  final bool synced;
  final bool verified;
  final String type; // 'payment' | 'topup'
  final String? rejectionReason;

  const WalletTransaction({
    required this.txId,
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.timestamp,
    required this.synced,
    required this.verified,
    required this.type,
    this.rejectionReason,
  });

  String get statusLabel {
    if (synced) return 'Liquidado';
    return rejectionReason == null ? 'Pendiente de liquidación' : 'Rechazado';
  }

  String? get rejectionMessage => switch (rejectionReason) {
    'insufficient_funds' => 'Saldo insuficiente al liquidar el pago.',
    'account_not_found' => 'Una de las cuentas no existe en este servidor.',
    'public_key_mismatch' => 'La clave del emisor no coincide con su cuenta.',
    'unsupported_payment_version' =>
      'Pago de una versión anterior. Revisa el historial antes de volver a enviarlo.',
    'balance_limit' => 'El cobro supera el saldo máximo de la cuenta receptora.',
    null => null,
    _ => 'El servidor rechazó este pago.',
  };

  Map<String, dynamic> toJson() => {
    'txId': txId,
    'title': title,
    'subtitle': subtitle,
    'amount': amount,
    'timestamp': timestamp,
    'synced': synced,
    'verified': verified,
    'type': type,
  };

  factory WalletTransaction.fromJson(Map<String, dynamic> json) {
    return WalletTransaction(
      txId: json['txId'] as String,
      title: (json['title'] ?? json['concept'] ?? 'Movimiento') as String,
      subtitle:
          (json['subtitle'] ?? json['toName'] ?? json['fromName'] ?? '')
              as String,
      amount: (json['amount'] as num).toDouble(),
      timestamp: (json['timestamp'] as num).toInt(),
      synced: (json['synced'] as bool?) ?? true,
      verified: (json['verified'] as bool?) ?? true,
      type: (json['type'] as String?) ?? 'payment',
    );
  }
}

class WalletStore extends ChangeNotifier {
  static const _kServerUrl = 'cerca_server_url_v1';
  static const _kToken = 'cerca_auth_token_v1';
  static const _kCedula = 'cerca_user_cedula_v1';
  static const _kName = 'cerca_user_name_v1';
  static const _kBalance = 'cerca_balance_v1';
  static const _kLastSync = 'cerca_last_sync_v1';
  static const _kSyncedTxs = 'cerca_synced_txs_v1';
  static const _kPendingTxs = 'cerca_pending_txs_v1';
  static const _kDarkMode = 'cerca_dark_mode_v1';
  static const _kAvatar = 'cerca_avatar_v1';
  static const _kBankData = 'cerca_bank_data_v1';
  static const _kKycVerified = 'cerca_kyc_verified_v1';
  static const _kKycDocName = 'cerca_kyc_doc_name_v1';

  final CercaOfflineSdk sdk = CercaOfflineSdk();
  final CercaApi api = CercaApi();

  StreamSubscription<List<ConnectivityResult>>? _connSub;

  bool initialized = false;
  bool isSyncing = false;
  bool isOnline = false;
  bool isDarkMode = false;
  String? lastSyncError;

  String serverUrl = CercaApi.defaultServerUrl;
  String? authToken;
  String? cedula;
  String? name;
  String? avatarBase64;
  String bankName = '';
  String bankPhone = '';
  String bankAccount = '';
  bool kycVerified = false;
  String? kycDocumentName;
  String publicKeyBase64 = '';
  double _serverBalance = 0.0;
  DateTime? lastSyncAt;

  List<WalletTransaction> _syncedTxs = [];
  List<Map<String, dynamic>> _pendingPayloads = [];

  bool get isLoggedIn => authToken != null && cedula != null && name != null;

  Iterable<Map<String, dynamic>> get _unresolved =>
      _pendingPayloads.where((p) => p['rejectionReason'] == null);

  int get pendingCount => _unresolved.length;

  /// Los cobros quedan fuera del saldo disponible hasta liquidarse.
  double get balance {
    double delta = 0.0;
    final settledIds = _syncedTxs.map((tx) => tx.txId).toSet();
    for (final p in _unresolved) {
      if (settledIds.contains(p['txId'])) continue;
      final direction = (p['direction'] as String?) ?? 'out';
      final amt = (p['amount'] as num).toDouble();
      if (direction != 'in') delta -= amt;
    }
    return ((_serverBalance + delta) * 100).round() / 100.0;
  }

  /// Lista combinada de movimientos (pendientes arriba + sincronizados)
  List<WalletTransaction> get allTransactions {
    final settledIds = _syncedTxs.map((tx) => tx.txId).toSet();
    final pendingModels = _pendingPayloads
        .where((p) => !settledIds.contains(p['txId']))
        .map((p) {
          final isIncoming = p['direction'] == 'in';
          final amt = (p['amount'] as num).toDouble();
          return WalletTransaction(
            txId: p['txId'] as String,
            title: (p['concept'] as String?)?.isNotEmpty == true
                ? p['concept'] as String
                : (isIncoming ? 'Cobro de ${p['fromUser']}' : 'Pago Cerca'),
            subtitle: isIncoming ? 'De ${p['fromUser']}' : 'Pago offline firmado',
            amount: isIncoming ? amt : -amt,
            timestamp: (p['timestamp'] as num).toInt(),
            synced: false,
            verified: true,
            type: 'payment',
            rejectionReason: p['rejectionReason'] as String?,
          );
        });

    final combined = [...pendingModels, ..._syncedTxs];
    combined.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return combined;
  }

  String _paymentQueueKey(String account) =>
      '$_kPendingTxs:${CercaApi.normalizeServerUrl(serverUrl)}:$account';

  List<Map<String, dynamic>> _readPaymentQueue(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).map((entry) {
      final payment = Map<String, dynamic>.from(entry as Map);
      if (payment['version'] != OfflinePaymentToken.currentVersion) {
        payment['rejectionReason'] = 'unsupported_payment_version';
      }
      return payment;
    }).toList();
  }

  String get initials {
    final parts = (name ?? 'C').trim().split(RegExp(r'\s+'));
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return parts.first
        .substring(0, parts.first.length >= 2 ? 2 : 1)
        .toUpperCase();
  }

  Future<void> toggleDarkMode() async {
    isDarkMode = !isDarkMode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDarkMode, isDarkMode);
  }

  Future<void> init() async {
    await sdk.initKeys();
    publicKeyBase64 = await sdk.getPublicKeyBase64();

    final prefs = await SharedPreferences.getInstance();
    isDarkMode = prefs.getBool(_kDarkMode) ?? false;
    serverUrl = CercaApi.normalizeServerUrl(CercaApi.defaultServerUrl);
    authToken = prefs.getString(_kToken);
    cedula = prefs.getString(_kCedula);
    name = prefs.getString(_kName);
    avatarBase64 = prefs.getString(_kAvatar);
    kycVerified = prefs.getBool(_kKycVerified) ?? false;
    kycDocumentName = prefs.getString(_kKycDocName);
    final rawBank = prefs.getString(_kBankData);
    if (rawBank != null && rawBank.isNotEmpty) {
      try {
        final b = jsonDecode(rawBank) as Map<String, dynamic>;
        bankName = (b['bank'] as String?) ?? '';
        bankPhone = (b['phone'] as String?) ?? '';
        bankAccount = (b['accountNumber'] as String?) ?? '';
      } catch (_) {}
    }
    _serverBalance = prefs.getDouble(_kBalance) ?? 0.0;

    final lastSyncStr = prefs.getString(_kLastSync);
    if (lastSyncStr != null) {
      lastSyncAt = DateTime.tryParse(lastSyncStr);
    }

    final rawSynced = prefs.getString(_kSyncedTxs);
    if (rawSynced != null && rawSynced.isNotEmpty) {
      final list = jsonDecode(rawSynced) as List<dynamic>;
      _syncedTxs = list
          .map((e) => WalletTransaction.fromJson(e as Map<String, dynamic>))
          .toList();
    }

    final account = cedula;
    if (account != null) {
      final queueKey = _paymentQueueKey(account);
      final stored = prefs.getString(queueKey);
      final legacy = prefs.getString(_kPendingTxs);
      _pendingPayloads = _readPaymentQueue(stored ?? legacy);
      if (legacy != null &&
          await prefs.setString(queueKey, jsonEncode(_pendingPayloads))) {
        await prefs.remove(_kPendingTxs);
      }
    }

    initialized = true;
    notifyListeners();

    // Escuchar cambios de conectividad para sincronizar automáticamente al recuperar internet
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      if (hasNet && isLoggedIn) {
        syncWithServer(silent: true);
      } else if (!hasNet) {
        isOnline = false;
        notifyListeners();
      }
    });

    if (isLoggedIn) {
      unawaited(syncWithServer(silent: true));
    }
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  Future<void> setServerUrl(String url) async {
    if (url.trim().isEmpty) return;
    final cleaned = CercaApi.normalizeServerUrl(url);
    if (cleaned == serverUrl) return;
    if (isLoggedIn) await logout();
    serverUrl = cleaned;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServerUrl, serverUrl);
    notifyListeners();
  }

  Future<void> login({required String cedulaInput, required String pin}) async {
    final data = await api.login(
      baseUrl: serverUrl,
      cedula: cedulaInput,
      pin: pin,
      publicKeyBase64: publicKeyBase64,
    );
    await _applyAuthResponse(data);
  }

  Future<void> register({
    required String cedulaInput,
    required String nameInput,
    required String pin,
    bool kycVerified = false,
    String? kycDocumentName,
  }) async {
    final data = await api.register(
      baseUrl: serverUrl,
      cedula: cedulaInput,
      name: nameInput,
      pin: pin,
      publicKeyBase64: publicKeyBase64,
      kycVerified: kycVerified,
      kycDocumentName: kycDocumentName,
    );
    await _applyAuthResponse(data);
  }

  void _applyUserProfileFields(Map<String, dynamic> user) {
    name = (user['name'] as String?) ?? name;
    if (user.containsKey('avatarBase64')) {
      avatarBase64 = user['avatarBase64'] as String?;
    }
    if (user['bankData'] is Map) {
      final b = Map<String, dynamic>.from(user['bankData'] as Map);
      bankName = (b['bank'] as String?) ?? '';
      bankPhone = (b['phone'] as String?) ?? '';
      bankAccount = (b['accountNumber'] as String?) ?? '';
    }
    if (user.containsKey('kycVerified')) {
      kycVerified = user['kycVerified'] == true;
    }
    if (user.containsKey('kycDocumentName')) {
      kycDocumentName = user['kycDocumentName'] as String?;
    }
  }

  Future<void> updateProfile({
    String? newName,
    String? newAvatarBase64,
    String? newBankName,
    String? newBankPhone,
    String? newBankAccount,
    bool? newKycVerified,
    String? newKycDocumentName,
  }) async {
    if (!isLoggedIn) {
      throw CercaApiException('Debes iniciar sesión primero.');
    }
    final data = await api.updateProfile(
      baseUrl: serverUrl,
      token: authToken!,
      name: newName,
      avatarBase64: newAvatarBase64,
      bankData: (newBankName != null || newBankPhone != null || newBankAccount != null)
          ? {
              'bank': newBankName ?? bankName,
              'phone': newBankPhone ?? bankPhone,
              'accountNumber': newBankAccount ?? bankAccount,
            }
          : null,
      kycVerified: newKycVerified,
      kycDocumentName: newKycDocumentName,
    );
    if (data['user'] is Map<String, dynamic>) {
      _applyUserProfileFields(data['user'] as Map<String, dynamic>);
    }
    await _persist();
    notifyListeners();
  }

  Future<void> changePin({
    required String currentPin,
    required String newPin,
  }) async {
    if (!isLoggedIn) {
      throw CercaApiException('Debes iniciar sesión primero.');
    }
    await api.changePin(
      baseUrl: serverUrl,
      token: authToken!,
      currentPin: currentPin,
      newPin: newPin,
    );
  }

  Future<void> clearSyncedCache() async {
    _syncedTxs = [];
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kSyncedTxs);
    notifyListeners();
    if (isLoggedIn) {
      await syncWithServer(silent: false);
    }
  }

  Future<void> _applyAuthResponse(Map<String, dynamic> data) async {
    final user = data['user'] as Map<String, dynamic>;
    final account = user['cedula'] as String;
    final prefs = await SharedPreferences.getInstance();
    authToken = data['token'] as String;
    cedula = account;
    _applyUserProfileFields(user);
    _serverBalance = (user['balance'] as num).toDouble();
    lastSyncAt = DateTime.now();
    isOnline = true;
    lastSyncError = null;
    _pendingPayloads = _readPaymentQueue(
      prefs.getString(_paymentQueueKey(account)),
    );
    _syncedTxs = _parseServerTransactions(
      data['transactions'] as List<dynamic>?,
    );

    await _persist();
    notifyListeners();
    if (pendingCount > 0) unawaited(syncWithServer(silent: true));
  }

  List<WalletTransaction> _parseServerTransactions(List<dynamic>? rawList) {
    if (rawList == null) return [];
    return rawList.map((item) {
      final m = item as Map<String, dynamic>;
      final amount = (m['amount'] as num).toDouble();
      final concept = (m['concept'] as String?) ?? 'Movimiento';
      final isIncoming = amount > 0;
      final counterparty = isIncoming
          ? ((m['fromName'] as String?) ?? (m['fromUser'] as String?) ?? '')
          : ((m['toName'] as String?) ?? (m['toUser'] as String?) ?? '');
      return WalletTransaction(
        txId: m['txId'] as String,
        title: concept,
        subtitle: counterparty.isNotEmpty
            ? (isIncoming ? 'De $counterparty' : 'Para $counterparty')
            : '',
        amount: amount,
        timestamp: (m['timestamp'] as num).toInt(),
        synced: true,
        verified: (m['verified'] as bool?) ?? true,
        type: (m['type'] as String?) ?? 'payment',
      );
    }).toList();
  }

  /// Prepara y firma un token offline SIN descontar saldo todavía
  Future<OfflinePaymentToken> prepareOutgoingPayment({
    required String toUser,
    required double amount,
    required String concept,
  }) async {
    if (!isLoggedIn) {
      throw const FormatException('Debes iniciar sesión primero.');
    }
    if (amount > balance) {
      throw const FormatException('Saldo insuficiente para este pago.');
    }
    return sdk.signPayment(
      fromUser: cedula!,
      toUser: toUser,
      amount: amount,
      concept: concept,
    );
  }

  /// Confirma y descuenta un pago saliente únicamente cuando fue entregado por NFC
  Future<void> commitOutgoingPayment(OfflinePaymentToken token) async {
    if (!isLoggedIn || token.fromUser != cedula) return;
    final alreadyRecorded =
        _pendingPayloads.any((p) => p['txId'] == token.txId) ||
        _syncedTxs.any((t) => t.txId == token.txId);
    if (alreadyRecorded) return;

    final entry = {...token.toJson(), 'direction': 'out'};
    _pendingPayloads.insert(0, entry);
    await _persist();
    notifyListeners();

    unawaited(syncWithServer(silent: true));
  }

  /// Verifica el token recibido y lo registra como pendiente de liquidación.
  Future<OfflinePaymentToken> claimIncomingToken(String rawJson) async {
    if (!isLoggedIn) {
      throw Exception('Debes iniciar sesión primero.');
    }

    final Map<String, dynamic> decoded;
    try {
      decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    } catch (_) {
      throw Exception('El código escaneado no pertenece a un pago Cerca.');
    }

    final parsed = OfflinePaymentToken.fromJson(decoded);

    if (parsed.toUser != cedula) {
      throw Exception('Este pago está firmado para otra cuenta.');
    }

    final alreadyClaimed =
        _pendingPayloads.any((p) => p['txId'] == parsed.txId) ||
        _syncedTxs.any((t) => t.txId == parsed.txId);
    if (alreadyClaimed) {
      throw Exception('Este pago ya fue cobrado anteriormente.');
    }

    final valid = await sdk.verifyToken(parsed);
    if (!valid) {
      throw Exception('Firma criptográfica Ed25519 inválida.');
    }

    if (parsed.toUser != cedula || !isLoggedIn) {
      throw Exception('La sesión cambió. Abre de nuevo la pantalla de cobro.');
    }
    final entry = {...parsed.toJson(), 'direction': 'in'};
    _pendingPayloads.insert(0, entry);
    await _persist();
    notifyListeners();

    unawaited(syncWithServer(silent: true));
    return parsed;
  }

  /// Sincroniza transacciones pendientes con el servidor de la laptop y actualiza el saldo real
  Future<bool> syncWithServer({bool silent = false}) async {
    if (!isLoggedIn || isSyncing) return false;
    final session = authToken!;
    final target = serverUrl;
    final batch = _unresolved.toList();
    var synced = false;
    isSyncing = true;
    if (!silent) lastSyncError = null;
    notifyListeners();

    try {
      final data = await api.sync(
        baseUrl: target,
        token: session,
        pendingTransactions: batch,
      );
      if (authToken != session || serverUrl != target) return false;

      final user = data['user'] as Map<String, dynamic>;
      final syncedIds = ((data['syncedTxIds'] as List<dynamic>?) ?? [])
          .map((e) => e.toString())
          .toSet();
      final rejected = <String, String>{};
      for (final item in (data['rejectedTxs'] as List<dynamic>?) ?? []) {
        final payment = item as Map<String, dynamic>;
        rejected[payment['txId'] as String] = payment['reason'] as String;
      }
      _pendingPayloads.removeWhere((p) => syncedIds.contains(p['txId']));
      for (final payment in _pendingPayloads) {
        final reason = rejected[payment['txId']];
        if (reason != null) payment['rejectionReason'] = reason;
      }

      _serverBalance = (user['balance'] as num).toDouble();
      _applyUserProfileFields(user);
      _syncedTxs = _parseServerTransactions(
        data['transactions'] as List<dynamic>?,
      );
      lastSyncAt = DateTime.now();
      isOnline = true;
      lastSyncError = null;

      await _persist();
      synced = true;
      return true;
    } on CercaApiException catch (e) {
      if (authToken != session || serverUrl != target) return false;
      isOnline = false;
      lastSyncError = e.message;
      return false;
    } catch (e) {
      if (authToken != session || serverUrl != target) return false;
      isOnline = false;
      lastSyncError = 'Sin conexión con el servidor';
      return false;
    } finally {
      if (authToken == session && serverUrl == target) {
        isSyncing = false;
        notifyListeners();
        if (synced && _unresolved.any((payment) => !batch.contains(payment))) {
          unawaited(syncWithServer(silent: true));
        }
      }
    }
  }

  Future<void> logout() async {
    authToken = null;
    cedula = null;
    name = null;
    avatarBase64 = null;
    bankName = '';
    bankPhone = '';
    bankAccount = '';
    kycVerified = false;
    kycDocumentName = null;
    _serverBalance = 0.0;
    lastSyncAt = null;
    _syncedTxs = [];
    _pendingPayloads = [];
    isSyncing = false;
    isOnline = false;
    lastSyncError = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kCedula);
    await prefs.remove(_kName);
    await prefs.remove(_kAvatar);
    await prefs.remove(_kBankData);
    await prefs.remove(_kKycVerified);
    await prefs.remove(_kKycDocName);
    await prefs.remove(_kBalance);
    await prefs.remove(_kLastSync);
    await prefs.remove(_kSyncedTxs);
    notifyListeners();
  }

  Future<void> _persist() async {
    final account = cedula;
    final session = authToken;
    final queueKey = account == null ? null : _paymentQueueKey(account);
    final payments = jsonEncode(_pendingPayloads);
    final prefs = await SharedPreferences.getInstance();
    if (queueKey != null && !await prefs.setString(queueKey, payments)) {
      throw StateError('No se pudo guardar la cola de pagos');
    }
    if (authToken != session) return;
    if (authToken != null) await prefs.setString(_kToken, authToken!);
    if (cedula != null) await prefs.setString(_kCedula, cedula!);
    if (name != null) await prefs.setString(_kName, name!);
    if (avatarBase64 != null && avatarBase64!.isNotEmpty) {
      await prefs.setString(_kAvatar, avatarBase64!);
    } else {
      await prefs.remove(_kAvatar);
    }
    await prefs.setString(
      _kBankData,
      jsonEncode({
        'bank': bankName,
        'phone': bankPhone,
        'accountNumber': bankAccount,
      }),
    );
    await prefs.setBool(_kKycVerified, kycVerified);
    if (kycDocumentName != null && kycDocumentName!.isNotEmpty) {
      await prefs.setString(_kKycDocName, kycDocumentName!);
    } else {
      await prefs.remove(_kKycDocName);
    }
    await prefs.setDouble(_kBalance, _serverBalance);
    if (lastSyncAt != null) {
      await prefs.setString(_kLastSync, lastSyncAt!.toIso8601String());
    }
    await prefs.setString(
      _kSyncedTxs,
      jsonEncode(_syncedTxs.map((e) => e.toJson()).toList()),
    );
  }
}
