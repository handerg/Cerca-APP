import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

class OfflinePaymentToken {
  final String txId;
  final String fromUser;
  final String toUser;
  final double amount;
  final String concept;
  final int timestamp;
  final String signatureBase64;
  final String publicKeyBase64;

  OfflinePaymentToken({
    required this.txId,
    required this.fromUser,
    this.toUser = '',
    required this.amount,
    this.concept = 'Pago Cerca',
    required this.timestamp,
    required this.signatureBase64,
    required this.publicKeyBase64,
  });

  String toPayload() =>
      '$txId|$fromUser|${amount.toStringAsFixed(2)}|$timestamp';

  Map<String, dynamic> toJson() => {
    'txId': txId,
    'fromUser': fromUser,
    if (toUser.isNotEmpty) 'toUser': toUser,
    'amount': amount,
    'concept': concept,
    'timestamp': timestamp,
    'sig': signatureBase64,
    'pub': publicKeyBase64,
  };

  OfflinePaymentToken copyWith({String? toUser}) => OfflinePaymentToken(
    txId: txId,
    fromUser: fromUser,
    toUser: toUser ?? this.toUser,
    amount: amount,
    concept: concept,
    timestamp: timestamp,
    signatureBase64: signatureBase64,
    publicKeyBase64: publicKeyBase64,
  );

  factory OfflinePaymentToken.fromJson(Map<String, dynamic> data) {
    return OfflinePaymentToken(
      txId: data['txId'] as String,
      fromUser: data['fromUser'] as String,
      toUser: (data['toUser'] as String?) ?? '',
      amount: (data['amount'] as num).toDouble(),
      concept: (data['concept'] as String?) ?? 'Pago Cerca',
      timestamp: (data['timestamp'] as num).toInt(),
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
    required double amount,
    String concept = 'Pago Cerca',
    bool persist = true,
  }) async {
    await initKeys(persist: persist);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final txId = 'TX-$nowMs';
    final roundedAmount = (amount * 100).round() / 100.0;
    final payload =
        '$txId|$fromUser|${roundedAmount.toStringAsFixed(2)}|$nowMs';

    final signature = await _algorithm.sign(
      utf8.encode(payload),
      keyPair: _keyPair!,
    );
    final pubKey = await _keyPair!.extractPublicKey();

    return OfflinePaymentToken(
      txId: txId,
      fromUser: fromUser,
      amount: roundedAmount,
      concept: concept.trim().isEmpty ? 'Pago Cerca' : concept.trim(),
      timestamp: nowMs,
      signatureBase64: base64Encode(signature.bytes),
      publicKeyBase64: base64Encode(pubKey.bytes),
    );
  }

  /// Verifica un token recibido por NFC sin consultar a un servidor
  Future<bool> verifyToken(OfflinePaymentToken token) async {
    try {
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
