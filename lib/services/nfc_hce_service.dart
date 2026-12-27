import 'package:flutter/services.dart';

class NfcHceService {
  static const MethodChannel _channel = MethodChannel('cerca/nfc_hce');

  static VoidCallback? _onPaymentDelivered;
  static void Function(String payload)? _onTokenReceived;
  static void Function(String message)? _onReaderError;
  static bool _handlerRegistered = false;

  static void _ensureHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPaymentDelivered') {
        _onPaymentDelivered?.call();
      } else if (call.method == 'onTokenReceived') {
        final payload = call.arguments as String?;
        if (payload != null && payload.isNotEmpty) {
          _onTokenReceived?.call(payload);
        }
      } else if (call.method == 'onNfcReadError') {
        final message = call.arguments as String?;
        if (message != null && message.isNotEmpty) {
          _onReaderError?.call(message);
        }
      }
    });
  }

  static Future<bool> isHceSupported() async {
    try {
      final result = await _channel.invokeMethod<bool>('isHceSupported');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> startEmulation({
    required String payload,
    VoidCallback? onDelivered,
  }) async {
    _ensureHandler();
    _onPaymentDelivered = onDelivered;
    try {
      final result = await _channel.invokeMethod<bool>('startEmulation', {
        'payload': payload,
      });
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopEmulation() async {
    _onPaymentDelivered = null;
    try {
      await _channel.invokeMethod<bool>('stopEmulation');
    } catch (_) {}
  }

  static Future<bool> startReader({
    required String account,
    required void Function(String payload) onTokenReceived,
    void Function(String message)? onError,
  }) async {
    _ensureHandler();
    _onTokenReceived = onTokenReceived;
    _onReaderError = onError;
    try {
      final result = await _channel.invokeMethod<bool>('startReader', {
        'account': account,
      });
      return result ?? false;
    } catch (_) {
      _onTokenReceived = null;
      _onReaderError = null;
      return false;
    }
  }

  static Future<void> stopReader() async {
    _onTokenReceived = null;
    _onReaderError = null;
    try {
      await _channel.invokeMethod<bool>('stopReader');
    } catch (_) {}
  }
}
