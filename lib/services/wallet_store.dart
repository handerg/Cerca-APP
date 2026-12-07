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

  const WalletTransaction({
    required this.txId,
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.timestamp,
    required this.synced,
    required this.verified,
    required this.type,
  });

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

  final CercaOfflineSdk sdk = CercaOfflineSdk();
  final CercaApi api = CercaApi();

  StreamSubscription<List<ConnectivityResult>>? _connSub;

  bool initialized = false;
  bool isSyncing = false;
  bool isOnline = false;
  String? lastSyncError;

  String serverUrl = CercaApi.defaultServerUrl;
  String? authToken;
  String? cedula;
  String? name;
  String publicKeyBase64 = '';
  double _serverBalance = 0.0;
  DateTime? lastSyncAt;

  List<WalletTransaction> _syncedTxs = [];
  List<Map<String, dynamic>> _pendingPayloads = [];

  bool get isLoggedIn => authToken != null && cedula != null && name != null;

  int get pendingCount => _pendingPayloads.length;

  /// Saldo efectivo visible: saldo del servidor +/- transacciones offline aún pendientes
  double get balance {
    double delta = 0.0;
    for (final p in _pendingPayloads) {
      final direction = (p['direction'] as String?) ?? 'out';
      final amt = (p['amount'] as num).toDouble();
      delta += direction == 'in' ? amt : -amt;
    }
    return ((_serverBalance + delta) * 100).round() / 100.0;
  }

  /// Lista combinada de movimientos (pendientes arriba + sincronizados)
  List<WalletTransaction> get allTransactions {
    final pendingIds = _pendingPayloads.map((e) => e['txId'] as String).toSet();
    final pendingModels = _pendingPayloads.map((p) {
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
      );
    }).toList();

    final settledModels = _syncedTxs
        .where((t) => !pendingIds.contains(t.txId))
        .toList();

    final combined = [...pendingModels, ...settledModels];
    combined.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return combined;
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

  Future<void> init() async {
    await sdk.initKeys();
    publicKeyBase64 = await sdk.getPublicKeyBase64();

    final prefs = await SharedPreferences.getInstance();
    serverUrl = prefs.getString(_kServerUrl) ?? CercaApi.defaultServerUrl;
    authToken = prefs.getString(_kToken);
    cedula = prefs.getString(_kCedula);
    name = prefs.getString(_kName);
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

    final rawPending = prefs.getString(_kPendingTxs);
    if (rawPending != null && rawPending.isNotEmpty) {
      final list = jsonDecode(rawPending) as List<dynamic>;
      _pendingPayloads = list
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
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
    final cleaned = url.trim();
    if (cleaned.isEmpty) return;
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
  }) async {
    final data = await api.register(
      baseUrl: serverUrl,
      cedula: cedulaInput,
      name: nameInput,
      pin: pin,
      publicKeyBase64: publicKeyBase64,
    );
    await _applyAuthResponse(data);
  }

  Future<void> _applyAuthResponse(Map<String, dynamic> data) async {
    final user = data['user'] as Map<String, dynamic>;
    authToken = data['token'] as String;
    cedula = user['cedula'] as String;
    name = user['name'] as String;
    _serverBalance = (user['balance'] as num).toDouble();
    lastSyncAt = DateTime.now();
    isOnline = true;
    lastSyncError = null;
    _pendingPayloads = [];
    _syncedTxs = _parseServerTransactions(
      data['transactions'] as List<dynamic>?,
    );

    await _persist();
    notifyListeners();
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
    required double amount,
    required String concept,
  }) async {
    if (!isLoggedIn) {
      throw Exception('Debes iniciar sesión primero.');
    }
    return sdk.signPayment(fromUser: cedula!, amount: amount, concept: concept);
  }

  /// Confirma y descuenta un pago saliente únicamente cuando fue entregado por NFC
  Future<void> commitOutgoingPayment(OfflinePaymentToken token) async {
    if (!isLoggedIn) return;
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

  /// Verifica un token recibido por NFC offline y lo agrega al saldo local + cola de sincronización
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

    if (parsed.fromUser.toUpperCase() == cedula!.toUpperCase()) {
      throw Exception('No puedes cobrar tu propio pago.');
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

    final withReceiver = parsed.copyWith(toUser: cedula!);
    final entry = {...withReceiver.toJson(), 'direction': 'in'};
    _pendingPayloads.insert(0, entry);
    await _persist();
    notifyListeners();

    unawaited(syncWithServer(silent: true));
    return withReceiver;
  }

  /// Sincroniza transacciones pendientes con el servidor de la laptop y actualiza el saldo real
  Future<bool> syncWithServer({bool silent = false}) async {
    if (!isLoggedIn || isSyncing) return false;
    isSyncing = true;
    if (!silent) lastSyncError = null;
    notifyListeners();

    try {
      final data = await api.sync(
        baseUrl: serverUrl,
        token: authToken!,
        publicKeyBase64: publicKeyBase64,
        pendingTransactions: _pendingPayloads,
      );

      final user = data['user'] as Map<String, dynamic>;
      final syncedIds = ((data['syncedTxIds'] as List<dynamic>?) ?? [])
          .map((e) => e.toString())
          .toSet();
      final rejectedIds = ((data['rejectedTxs'] as List<dynamic>?) ?? [])
          .map((e) => (e as Map<String, dynamic>)['txId']?.toString() ?? '')
          .toSet();

      _pendingPayloads.removeWhere(
        (p) => syncedIds.contains(p['txId']) || rejectedIds.contains(p['txId']),
      );

      _serverBalance = (user['balance'] as num).toDouble();
      name = (user['name'] as String?) ?? name;
      _syncedTxs = _parseServerTransactions(
        data['transactions'] as List<dynamic>?,
      );
      lastSyncAt = DateTime.now();
      isOnline = true;
      lastSyncError = null;

      await _persist();
      isSyncing = false;
      notifyListeners();
      return true;
    } on CercaApiException catch (e) {
      isOnline = false;
      lastSyncError = e.message;
      isSyncing = false;
      notifyListeners();
      return false;
    } catch (e) {
      isOnline = false;
      lastSyncError = 'Sin conexión con el servidor';
      isSyncing = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> logout() async {
    authToken = null;
    cedula = null;
    name = null;
    _serverBalance = 0.0;
    lastSyncAt = null;
    _syncedTxs = [];
    _pendingPayloads = [];
    isOnline = false;
    lastSyncError = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kToken);
    await prefs.remove(_kCedula);
    await prefs.remove(_kName);
    await prefs.remove(_kBalance);
    await prefs.remove(_kLastSync);
    await prefs.remove(_kSyncedTxs);
    await prefs.remove(_kPendingTxs);
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    if (authToken != null) await prefs.setString(_kToken, authToken!);
    if (cedula != null) await prefs.setString(_kCedula, cedula!);
    if (name != null) await prefs.setString(_kName, name!);
    await prefs.setDouble(_kBalance, _serverBalance);
    if (lastSyncAt != null) {
      await prefs.setString(_kLastSync, lastSyncAt!.toIso8601String());
    }
    await prefs.setString(
      _kSyncedTxs,
      jsonEncode(_syncedTxs.map((e) => e.toJson()).toList()),
    );
    await prefs.setString(_kPendingTxs, jsonEncode(_pendingPayloads));
  }
}
