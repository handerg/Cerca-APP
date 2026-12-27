import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

class OfflinePaymentToken {
  static const currentVersion = 2;
  static const currency = 'USD';
  static const maxAmountMinor = 9000000000000;
  static final _accountPattern = RegExp(r'^[A-Z0-9][A-Z0-9.-]{3,39}$');

  final int version;
  final String txId;
  final String fromUser;
  final String toUser;
  final int amountMinor;
  final String concept;
  final int timestamp;
  final String signatureBase64;
  final String publicKeyBase64;

  OfflinePaymentToken({
    this.version = currentVersion,
    required this.txId,
    required this.fromUser,
    required this.toUser,
    required this.amountMinor,
    this.concept = 'Pago Cerca',
    required this.timestamp,
    required this.signatureBase64,
    required this.publicKeyBase64,
  });

  double get amount => amountMinor / 100;

  static String normalizeAccount(String value) =>
      value.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');

  static bool isValidAccount(String value) => _accountPattern.hasMatch(value);

  String toPayload() =>
      _signingPayload(version, txId, fromUser, toUser, amountMinor, timestamp);

  static String _signingPayload(
    int version,
    String txId,
    String fromUser,
    String toUser,
    int amountMinor,
    int timestamp,
  ) => '$version|$txId|$fromUser|$toUser|$currency|$amountMinor|$timestamp';

  Map<String, dynamic> toJson() => {
    'version': version,
    'txId': txId,
    'fromUser': fromUser,
    'toUser': toUser,
    'currency': currency,
    'amountMinor': amountMinor,
    'amount': amount,
    'concept': concept,
    'timestamp': timestamp,
    'sig': signatureBase64,
    'pub': publicKeyBase64,
  };

  factory OfflinePaymentToken.fromJson(Map<String, dynamic> data) {
    if (data['version'] != currentVersion || data['currency'] != currency) {
      throw const FormatException('Formato de pago incompatible.');
    }
    return OfflinePaymentToken(
      txId: data['txId'] as String,
      fromUser: data['fromUser'] as String,
      toUser: data['toUser'] as String,
      amountMinor: data['amountMinor'] as int,
      concept: (data['concept'] as String?) ?? 'Pago Cerca',
      timestamp: data['timestamp'] as int,
      signatureBase64: (data['sig'] ?? data['signatureBase64']) as String,
      publicKeyBase64: (data['pub'] ?? data['publicKeyBase64']) as String,
    );
  }
}

class CercaOfflineSdk {
  static const _seedStorageKey = 'cerca_ed25519_seed_v1';

  final _algorithm = Ed25519();
  SimpleKeyPair? _keyPair;

  /// Carga o genera un par de llaves Ed25519 persistente en el dispositivo
  Future<void> initKeys({bool persist = true}) async {
    if (_keyPair != null) return;

    if (persist) {
      final prefs = await SharedPreferences.getInstance();
      final savedSeed = prefs.getString(_seedStorageKey);
      if (savedSeed != null && savedSeed.isNotEmpty) {
        final seedBytes = base64Decode(savedSeed);
        if (seedBytes.length == 32) {
          _keyPair = await _algorithm.newKeyPairFromSeed(seedBytes);
          return;
        }
      }
      final generated = await _algorithm.newKeyPair();
      final privateBytes = await generated.extractPrivateKeyBytes();
      await prefs.setString(_seedStorageKey, base64Encode(privateBytes));
      _keyPair = generated;
    } else {
      _keyPair = await _algorithm.newKeyPair();
    }
  }

  Future<String> getPublicKeyBase64({bool persist = true}) async {
    await initKeys(persist: persist);
    final pubKey = await _keyPair!.extractPublicKey();
    return base64Encode(pubKey.bytes);
  }

  /// Firma un token de pago completamente offline
  Future<OfflinePaymentToken> signPayment({
    required String fromUser,
    required String toUser,
    required double amount,
    String concept = 'Pago Cerca',
    bool persist = true,
  }) async {
    fromUser = OfflinePaymentToken.normalizeAccount(fromUser);
    toUser = OfflinePaymentToken.normalizeAccount(toUser);
    if (!OfflinePaymentToken.isValidAccount(fromUser) ||
        !OfflinePaymentToken.isValidAccount(toUser) ||
        fromUser == toUser) {
      throw const FormatException('Ingresa la cédula de otra cuenta Cerca.');
    }
    if (!amount.isFinite ||
        amount <= 0 ||
        amount > OfflinePaymentToken.maxAmountMinor / 100) {
      throw const FormatException('Monto inválido.');
    }
    final amountMinor = (amount * 100).round();
    if (amountMinor == 0) throw const FormatException('Monto inválido.');
    await initKeys(persist: persist);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final random = Random.secure();
    final id = List.generate(16, (_) => random.nextInt(256))
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final txId = 'TX-$id';
    final payload = OfflinePaymentToken._signingPayload(
      OfflinePaymentToken.currentVersion,
      txId,
      fromUser,
      toUser,
      amountMinor,
      nowMs,
    );

    final signature = await _algorithm.sign(
      utf8.encode(payload),
      keyPair: _keyPair!,
    );
    final pubKey = await _keyPair!.extractPublicKey();

    return OfflinePaymentToken(
      txId: txId,
      fromUser: fromUser,
      toUser: toUser,
      amountMinor: amountMinor,
      concept: concept.trim().isEmpty ? 'Pago Cerca' : concept.trim(),
      timestamp: nowMs,
      signatureBase64: base64Encode(signature.bytes),
      publicKeyBase64: base64Encode(pubKey.bytes),
    );
  }

  /// Verifica un token recibido por NFC sin consultar a un servidor
  Future<bool> verifyToken(OfflinePaymentToken token) async {
    try {
      if (token.version != OfflinePaymentToken.currentVersion ||
          !RegExp(r'^TX-[a-f0-9]{32}$').hasMatch(token.txId) ||
          !OfflinePaymentToken.isValidAccount(token.fromUser) ||
          !OfflinePaymentToken.isValidAccount(token.toUser) ||
          token.fromUser == token.toUser ||
          token.amountMinor <= 0 ||
          token.amountMinor > OfflinePaymentToken.maxAmountMinor ||
          token.timestamp <= 0 ||
          token.timestamp > 9007199254740991) {
        return false;
      }
      final pubBytes = base64Decode(token.publicKeyBase64);
      final sigBytes = base64Decode(token.signatureBase64);
      if (pubBytes.length != 32 || sigBytes.length != 64) return false;
      final pubKey = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);
      final signature = Signature(sigBytes, publicKey: pubKey);
      return await _algorithm.verify(
        utf8.encode(token.toPayload()),
        signature: signature,
      );
    } catch (_) {
      return false;
    }
  }
}
