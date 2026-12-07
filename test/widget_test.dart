import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:cerca_app/sdk/cerca_sdk.dart';

void main() {
  test('CercaOfflineSdk signs, serializes, and verifies Ed25519 payment token', () async {
    final sdk = CercaOfflineSdk();
    final token = await sdk.signPayment(
      fromUser: 'V-30.851.791',
      amount: 1.50,
      concept: 'Café',
      persist: false,
    );

    final decoded = OfflinePaymentToken.fromJson(
      jsonDecode(jsonEncode(token.toJson())) as Map<String, dynamic>,
    );
    expect(decoded.concept, 'Café');
    expect(await sdk.verifyToken(decoded), isTrue);

    final tampered = OfflinePaymentToken(
      txId: token.txId,
      fromUser: token.fromUser,
      amount: 99.99,
      concept: token.concept,
      timestamp: token.timestamp,
      signatureBase64: token.signatureBase64,
      publicKeyBase64: token.publicKeyBase64,
    );
    expect(await sdk.verifyToken(tampered), isFalse);
  });
}
