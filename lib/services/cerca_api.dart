import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;

class CercaApiException implements Exception {
  final String message;
  final int? statusCode;

  CercaApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class CercaApi {
  static const String defaultServerUrl = 'http://192.168.1.7:3000';
  static const Duration _timeout = Duration(seconds: 6);

  String _cleanUrl(String baseUrl) {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) return defaultServerUrl;
    final withScheme = trimmed.startsWith('http://') || trimmed.startsWith('https://')
        ? trimmed
        : 'http://$trimmed';
    return withScheme.endsWith('/')
        ? withScheme.substring(0, withScheme.length - 1)
        : withScheme;
  }

  Future<bool> checkHealth(String baseUrl) async {
    try {
      final uri = Uri.parse('${_cleanUrl(baseUrl)}/api/health');
      final res = await http.get(uri).timeout(_timeout);
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return data['ok'] == true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> login({
    required String baseUrl,
    required String cedula,
    required String pin,
    required String publicKeyBase64,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/auth/login',
      body: {
        'cedula': cedula.trim(),
        'pin': pin.trim(),
        'publicKeyBase64': publicKeyBase64,
      },
    );
  }

  Future<Map<String, dynamic>> register({
    required String baseUrl,
    required String cedula,
    required String name,
    required String pin,
    required String publicKeyBase64,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/auth/register',
      body: {
        'cedula': cedula.trim(),
        'name': name.trim(),
        'pin': pin.trim(),
        'publicKeyBase64': publicKeyBase64,
      },
    );
  }

  Future<Map<String, dynamic>> sync({
    required String baseUrl,
    required String token,
    required String publicKeyBase64,
    required List<Map<String, dynamic>> pendingTransactions,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/sync',
      token: token,
      body: {
        'publicKeyBase64': publicKeyBase64,
        'pendingTransactions': pendingTransactions,
      },
    );
  }

  Future<Map<String, dynamic>> _post({
    required String baseUrl,
    required String path,
    required Map<String, dynamic> body,
    String? token,
  }) async {
    try {
      final uri = Uri.parse('${_cleanUrl(baseUrl)}$path');
      final headers = <String, String>{
        'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };
      final res = await http
          .post(uri, headers: headers, body: jsonEncode(body))
          .timeout(_timeout);

      final Map<String, dynamic> decoded = res.body.isNotEmpty
          ? (jsonDecode(res.body) as Map<String, dynamic>)
          : <String, dynamic>{};

      if (res.statusCode >= 200 && res.statusCode < 300) {
        return decoded;
      }
      throw CercaApiException(
        (decoded['error'] as String?) ?? 'Error del servidor (${res.statusCode})',
        statusCode: res.statusCode,
      );
    } on CercaApiException {
      rethrow;
    } on SocketException {
      throw CercaApiException(
        'No se pudo conectar con el servidor. Verifica Wi-Fi y la IP configurada.',
      );
    } on TimeoutException {
      throw CercaApiException(
        'Tiempo de espera agotado al conectar con el servidor.',
      );
    } catch (e) {
      throw CercaApiException('Error de conexión: $e');
    }
  }
}
