import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

class AppUpdateInfo {
  final String versionName;
  final int versionCode;
  final String notes;
  final String apkFullUrl;
  final int apkSize;

  const AppUpdateInfo({
    required this.versionName,
    required this.versionCode,
    required this.notes,
    required this.apkFullUrl,
    required this.apkSize,
  });
}

class AppUpdater {
  static const MethodChannel _channel = MethodChannel('cerca/updater');

  static String _cleanUrl(String baseUrl) {
    final trimmed = baseUrl.trim();
    final withScheme =
        trimmed.startsWith('http://') || trimmed.startsWith('https://')
            ? trimmed
            : 'http://$trimmed';
    return withScheme.endsWith('/')
        ? withScheme.substring(0, withScheme.length - 1)
        : withScheme;
  }

  static Future<Map<String, dynamic>?> getLocalAppInfo() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getAppInfo');
      return raw;
    } catch (_) {
      return null;
    }
  }

  static Future<AppUpdateInfo?> checkForUpdate(String serverUrl) async {
    if (!Platform.isAndroid) return null;
    try {
      final local = await getLocalAppInfo();
      if (local == null) return null;
      final localCode = (local['versionCode'] as num?)?.toInt() ?? 1;

      final base = _cleanUrl(serverUrl);
      final res = await http
          .get(Uri.parse('$base/api/app/version'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final remoteCode = (data['versionCode'] as num?)?.toInt() ?? 0;
      final apkAvailable = data['apkAvailable'] == true;
      if (!apkAvailable || remoteCode <= localCode) return null;

      final apkPath = (data['apkUrl'] as String?) ?? '/downloads/cerca-latest.apk';
      final apkFullUrl =
          apkPath.startsWith('http://') || apkPath.startsWith('https://')
              ? apkPath
              : '$base$apkPath';

      return AppUpdateInfo(
        versionName: (data['versionName'] as String?) ?? '$remoteCode',
        versionCode: remoteCode,
        notes: (data['notes'] as String?) ?? 'Nueva versión disponible.',
        apkFullUrl: apkFullUrl,
        apkSize: (data['apkSize'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<String> downloadApk(
    AppUpdateInfo info, {
    void Function(double progress)? onProgress,
  }) async {
    final local = await getLocalAppInfo();
    final cacheDir = (local?['cacheDir'] as String?) ?? Directory.systemTemp.path;
    final apkFile = File('$cacheDir/cerca-update.apk');
    if (await apkFile.exists()) {
      await apkFile.delete();
    }

    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(info.apkFullUrl));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('Error descargando APK (HTTP ${response.statusCode})');
      }

      final totalBytes = response.contentLength ?? info.apkSize;
      var receivedBytes = 0;
      final sink = apkFile.openWrite();

      await for (final chunk in response.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0 && onProgress != null) {
          onProgress((receivedBytes / totalBytes).clamp(0.0, 1.0));
        }
      }

      await sink.flush();
      await sink.close();
      onProgress?.call(1.0);
      return apkFile.path;
    } finally {
      client.close();
    }
  }

  static Future<String> installApk(String filePath) async {
    final res = await _channel.invokeMethod<String>('installApk', {
      'path': filePath,
    });
    return res ?? 'started';
  }

  static Future<void> showUpdateDialog(
    BuildContext context,
    AppUpdateInfo info,
  ) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _UpdateDialog(info: info),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  final AppUpdateInfo info;

  const _UpdateDialog({required this.info});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  double _progress = 0;
  String? _downloadedPath;
  String? _statusMessage;
  String? _error;

  Future<void> _startUpdate() async {
    setState(() {
      _downloading = true;
      _error = null;
      _statusMessage = 'Descargando actualización...';
    });

    try {
      final path = _downloadedPath ??
          await AppUpdater.downloadApk(
            widget.info,
            onProgress: (p) {
              if (!mounted) return;
              setState(() => _progress = p);
            },
          );
      _downloadedPath = path;

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _statusMessage = 'Abriendo instalador de Android...';
      });

      final result = await AppUpdater.installApk(path);
      if (!mounted) return;

      if (result == 'permission_required') {
        setState(() {
          _statusMessage =
              'Activa "Permitir desde esta fuente" en Ajustes y vuelve a tocar "Instalar".';
        });
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = 'No se pudo completar la actualización: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final sizeMb = widget.info.apkSize > 0
        ? ' (${(widget.info.apkSize / (1024 * 1024)).toStringAsFixed(1)} MB)'
        : '';

    return AlertDialog(
      title: Text('Actualización v${widget.info.versionName}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.info.notes),
          if (sizeMb.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Tamaño$sizeMb',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _progress > 0 ? _progress : null),
            const SizedBox(height: 8),
            Text(
              '${(_progress * 100).toStringAsFixed(0)}%',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (_statusMessage != null && !_downloading) ...[
            const SizedBox(height: 12),
            Text(
              _statusMessage!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(color: Colors.red, fontSize: 12),
            ),
          ],
        ],
      ),
      actions: [
        if (!_downloading)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Más tarde'),
          ),
        FilledButton(
          onPressed: _downloading ? null : _startUpdate,
          child: Text(_downloadedPath != null ? 'Instalar' : 'Actualizar ahora'),
        ),
      ],
    );
  }
}
