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
  static const String defaultServerUrl = 'https://servidor.tailf02f09.ts.net:8443';
  static const Duration _timeout = Duration(seconds: 6);

  static String normalizeServerUrl(String baseUrl) {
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
      final uri = Uri.parse('${normalizeServerUrl(baseUrl)}/api/health');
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
    bool kycVerified = false,
    String? kycDocumentName,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/auth/register',
      body: {
        'cedula': cedula.trim(),
        'name': name.trim(),
        'pin': pin.trim(),
        'publicKeyBase64': publicKeyBase64,
        'kycVerified': kycVerified,
        if (kycDocumentName != null && kycDocumentName.isNotEmpty)
          'kycDocumentName': kycDocumentName.trim(),
      },
    );
  }

  Future<Map<String, dynamic>> updateProfile({
    required String baseUrl,
    required String token,
    String? name,
    String? avatarBase64,
    Map<String, String>? bankData,
    bool? kycVerified,
    String? kycDocumentName,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/profile',
      token: token,
      body: {
        if (name != null) 'name': name.trim(),
        'avatarBase64': ?avatarBase64,
        'bankData': ?bankData,
        'kycVerified': ?kycVerified,
        'kycDocumentName': ?kycDocumentName,
      },
    );
  }

  Future<Map<String, dynamic>> changePin({
    required String baseUrl,
    required String token,
    required String currentPin,
    required String newPin,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/auth/change-pin',
      token: token,
      body: {
        'currentPin': currentPin.trim(),
        'newPin': newPin.trim(),
      },
    );
  }

  Future<List<Map<String, dynamic>>> getRequests({
    required String baseUrl,
    required String token,
  }) async {
    try {
      final uri = Uri.parse('${normalizeServerUrl(baseUrl)}/api/requests');
      final res = await http.get(
        uri,
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(_timeout);
      final decoded = res.body.isNotEmpty
          ? (jsonDecode(res.body) as Map<String, dynamic>)
          : <String, dynamic>{};
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final raw = (decoded['requests'] as List<dynamic>?) ?? [];
        return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
      throw CercaApiException(
        (decoded['error'] as String?) ?? 'Error cargando solicitudes',
        statusCode: res.statusCode,
      );
    } on CercaApiException {
      rethrow;
    } catch (e) {
      throw CercaApiException('No se pudieron cargar las solicitudes: $e');
    }
  }

  Future<Map<String, dynamic>> createRequest({
    required String baseUrl,
    required String token,
    required String type,
    required double amount,
    String reference = '',
    String bank = '',
    String phone = '',
    String accountNumber = '',
    String note = '',
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/requests',
      token: token,
      body: {
        'type': type,
        'amount': amount,
        'reference': reference.trim(),
        'bank': bank.trim(),
        'phone': phone.trim(),
        'accountNumber': accountNumber.trim(),
        'note': note.trim(),
      },
    );
  }

  Future<Map<String, dynamic>> sync({
    required String baseUrl,
    required String token,
    required List<Map<String, dynamic>> pendingTransactions,
  }) {
    return _post(
      baseUrl: baseUrl,
      path: '/api/sync',
      token: token,
      body: {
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
      final uri = Uri.parse('${normalizeServerUrl(baseUrl)}$path');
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
