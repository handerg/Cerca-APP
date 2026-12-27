import 'dart:io';

import 'package:flutter/services.dart';

class IdCardScanResult {
  final String rawText;
  final String cedulaPrefix;
  final String cedulaNumber;
  final String fullName;
  final String firstNames;
  final String lastNames;

  const IdCardScanResult({
    required this.rawText,
    required this.cedulaPrefix,
    required this.cedulaNumber,
    required this.fullName,
    this.firstNames = '',
    this.lastNames = '',
  });

  bool get hasCedula => cedulaNumber.length >= 6 && cedulaNumber.length <= 9;
}

class MediaKycService {
  static const MethodChannel _channel = MethodChannel('cerca/media');

  static const Set<String> _reservedWords = {
    'REPUBLICA',
    'BOLIVARIANA',
    'VENEZUELA',
    'CEDULA',
    'IDENTIDAD',
    'APELLIDO',
    'APELLIDOS',
    'NOMBRE',
    'NOMBRES',
    'NACIMIENTO',
    'EXPEDICION',
    'VENCIMIENTO',
    'ESTADO',
    'CIVIL',
    'SOLTERO',
    'SOLTERA',
    'CASADO',
    'CASADA',
    'DIVORCIADO',
    'DIVORCIADA',
    'VIUDO',
    'VIUDA',
    'VENEZOLANO',
    'VENEZOLANA',
    'EXTRANJERO',
    'EXTRANJERA',
    'DIRECTOR',
    'DIRECTORA',
    'FIRMA',
    'TITULAR',
    'SAIME',
    'MINISTERIO',
    'PODER',
    'POPULAR',
    'INTERIOR',
    'JUSTICIA',
    'PAZ',
    'EDO',
    'FEC',
    'FECHA',
    'NACIONALIDAD',
    'SEXO',
    'MASCULINO',
    'FEMENINO',
    'NO',
    'DE',
    'DEL',
    'LA',
    'EL',
  };

  /// Opens gallery or camera, crops & compresses a 320x320 JPG, returns base64.
  static Future<String?> pickProfilePhoto({String source = 'gallery'}) async {
    if (!Platform.isAndroid) return null;
    final b64 = await _channel.invokeMethod<String>('pickProfilePhoto', {
      'source': source,
    });
    return (b64 != null && b64.isNotEmpty) ? b64 : null;
  }

  /// Captures or picks a photo of a Venezuelan laminated ID card and parses
  /// prefix (V/E), number (digits only) and full name from ML Kit rawText.
  static Future<IdCardScanResult?> scanIdCard({String source = 'camera'}) async {
    if (!Platform.isAndroid) return null;
    final raw = await _channel.invokeMapMethod<String, dynamic>('scanIdCard', {
      'source': source,
    });
    if (raw == null) return null;

    final rawText = (raw['rawText'] as String?) ?? '';
    final parsed = parseVenezuelanIdText(rawText);

    // Fallback to native fields only if Dart parser didn't find them
    final fallbackNum = (raw['cedulaNumber'] as String?) ?? '';
    final fallbackPrefix = (raw['cedulaPrefix'] as String?) ?? 'V';
    final fallbackName = (raw['fullName'] as String?) ?? '';

    return IdCardScanResult(
      rawText: rawText,
      cedulaPrefix: parsed.hasCedula ? parsed.cedulaPrefix : fallbackPrefix,
      cedulaNumber: parsed.hasCedula ? parsed.cedulaNumber : fallbackNum,
      fullName: parsed.fullName.isNotEmpty ? parsed.fullName : fallbackName,
      firstNames: parsed.firstNames,
      lastNames: parsed.lastNames,
    );
  }

  /// Pure Dart parser for Venezuelan SAIME laminated ID cards (handles glare,
  /// OCR digit/letter confusions, missing dots, split lines and noisy labels).
  static IdCardScanResult parseVenezuelanIdText(String rawText) {
    final normalizedFull = _stripAccents(rawText).toUpperCase();
    final lines = normalizedFull
        .split(RegExp(r'[\r\n]+'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // 1. Detect nationality prefix (V or E)
    var prefix = 'V';
    if (normalizedFull.contains('EXTRANJER')) {
      prefix = 'E';
    }

    // 2. Extract Cedula number
    var number = '';

    // Pass A: Explicit V/E + formatted or raw number (allowing OCR typos like O->0, l->1)
    final explicitRegex = RegExp(
      r'\b([VE])\s*[-:.]?\s*([0-9OILSB]{1,2}[.,\s]?[0-9OILSB]{3}[.,\s]?[0-9OILSB]{3}|[0-9OILSB]{6,9})\b',
    );
    for (final line in lines) {
      // Skip date lines
      if (RegExp(r'\d{2}\s*/\s*\d{2}\s*/\s*\d{4}').hasMatch(line)) continue;
      final m = explicitRegex.firstMatch(line);
      if (m != null) {
        final candidate = _fixOcrDigits(m.group(2)!);
        if (_isPlausibleVenezuelanCedula(candidate)) {
          prefix = m.group(1)!;
          number = candidate;
          break;
        }
      }
    }

    // Pass B: V/E on one line and the number on the very next line
    if (number.isEmpty) {
      for (var i = 0; i < lines.length - 1; i++) {
        if (lines[i] == 'V' || lines[i] == 'E' || lines[i] == 'V-' || lines[i] == 'E-') {
          final nextCand = _extractBestNumberFromLine(lines[i + 1]);
          if (nextCand.isNotEmpty) {
            prefix = lines[i][0];
            number = nextCand;
            break;
          }
        }
      }
    }

    // Pass C: Formatted number with dots/commas/spaces (XX.XXX.XXX) anywhere outside date lines
    if (number.isEmpty) {
      final dottedRegex = RegExp(r'\b([0-9OILSB]{1,2}[.,\s][0-9OILSB]{3}[.,\s][0-9OILSB]{3})\b');
      for (final line in lines) {
        if (RegExp(r'\d{2}\s*/\s*\d{2}\s*/\s*\d{4}').hasMatch(line)) continue;
        final m = dottedRegex.firstMatch(line);
        if (m != null) {
          final candidate = _fixOcrDigits(m.group(1)!);
          if (_isPlausibleVenezuelanCedula(candidate)) {
            number = candidate;
            break;
          }
        }
      }
    }

    // Pass D: Plain 7-8 digit number not part of a date or long SAIME barcode/serial
    if (number.isEmpty) {
      for (final line in lines) {
        if (RegExp(r'\d{2}\s*/\s*\d{2}\s*/\s*\d{4}').hasMatch(line)) continue;
        if (line.contains('NACIM') || line.contains('EXPED') || line.contains('VENC')) {
          continue;
        }
        final cand = _extractBestNumberFromLine(line);
        if (cand.isNotEmpty) {
          number = cand;
          break;
        }
      }
    }

    // 3. Extract APELLIDOS and NOMBRES (fuzzy label matching)
    String apellidos = '';
    String nombres = '';

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_isApellidoLabel(line)) {
        final inline = _cleanNameCandidate(
          line.replaceFirst(RegExp(r'^.*APELLID[A-Z0-9]*\s*[:.\-]?'), ''),
        );
        if (inline.isNotEmpty) {
          apellidos = inline;
        } else {
          apellidos = _findNextNameLine(lines, i + 1);
        }
      } else if (_isNombreLabel(line)) {
        final inline = _cleanNameCandidate(
          line.replaceFirst(RegExp(r'^.*NOMBR[A-Z0-9]*\s*[:.\-]?'), ''),
        );
        if (inline.isNotEmpty) {
          nombres = inline;
        } else {
          nombres = _findNextNameLine(lines, i + 1);
        }
      }
    }

    // Fallback: if labels were washed out by glare, pick uppercase human-name lines
    if (nombres.isEmpty && apellidos.isEmpty) {
      final candidates = <String>[];
      for (final line in lines) {
        final cleaned = _cleanNameCandidate(line);
        final words = cleaned.split(' ').where((w) => w.length >= 2).toList();
        if (words.length >= 2 && words.length <= 4 && !RegExp(r'\d').hasMatch(line)) {
          candidates.add(cleaned);
        }
      }
      if (candidates.length >= 2) {
        apellidos = candidates[0];
        nombres = candidates[1];
      } else if (candidates.length == 1) {
        nombres = candidates[0];
      }
    }

    final firstFmt = _toTitleCase(nombres);
    final lastFmt = _toTitleCase(apellidos);
    final fullName = [firstFmt, lastFmt].where((s) => s.isNotEmpty).join(' ').trim();

    return IdCardScanResult(
      rawText: rawText,
      cedulaPrefix: prefix,
      cedulaNumber: number,
      fullName: fullName,
      firstNames: firstFmt,
      lastNames: lastFmt,
    );
  }

  static bool _isApellidoLabel(String line) {
    return RegExp(r'APELLID[O0I1S]{1,3}\b').hasMatch(line) ||
        line.startsWith('APELL');
  }

  static bool _isNombreLabel(String line) {
    return RegExp(r'NOMBR[E3S]{1,2}\b').hasMatch(line) ||
        line.startsWith('NOMB');
  }

  static String _findNextNameLine(List<String> lines, int startIndex) {
    for (var j = startIndex; j < lines.length && j < startIndex + 3; j++) {
      final line = lines[j];
      if (_isApellidoLabel(line) ||
          _isNombreLabel(line) ||
          line.contains('NACIM') ||
          line.contains('EXPED') ||
          line.contains('VENC') ||
          line.contains('CIVIL')) {
        break;
      }
      final cleaned = _cleanNameCandidate(line);
      if (cleaned.isNotEmpty) return cleaned;
    }
    return '';
  }

  static String _cleanNameCandidate(String raw) {
    final onlyLetters = raw
        .replaceAll(RegExp(r'[^A-Z\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (onlyLetters.isEmpty) return '';
    final words = onlyLetters
        .split(' ')
        .where((w) => w.length >= 2 && !_reservedWords.contains(w))
        .toList();
    if (words.isEmpty) return '';
    return words.join(' ');
  }

  static String _extractBestNumberFromLine(String line) {
    final matches = RegExp(r'\b([0-9OILSB][0-9OILSB.,\s]{5,11}[0-9OILSB])\b')
        .allMatches(line);
    for (final m in matches) {
      final fixed = _fixOcrDigits(m.group(1)!);
      if (_isPlausibleVenezuelanCedula(fixed)) {
        return fixed;
      }
    }
    return '';
  }

  static String _fixOcrDigits(String input) {
    return input
        .replaceAll('O', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1')
        .replaceAll('S', '5')
        .replaceAll('B', '8')
        .replaceAll(RegExp(r'[^\d]'), '');
  }

  static bool _isPlausibleVenezuelanCedula(String digits) {
    if (digits.length < 6 || digits.length > 9) return false;
    final val = int.tryParse(digits);
    if (val == null) return false;
    // Venezuelan cedulas range roughly from 500,000 up to ~99,999,999 (E can reach 80M+)
    return val >= 500000 && val <= 99999999;
  }

  static String _toTitleCase(String input) {
    return input
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}')
        .join(' ');
  }

  /// Checks whether the typed name matches the OCR-extracted name
  /// (accent-insensitive, order-independent, tolerates 1 OCR typo per word).
  static bool namesMatch(String typed, String scanned) {
    final normA = _normalizeText(typed);
    final normB = _normalizeText(scanned);
    if (normA.isEmpty || normB.isEmpty) return true;
    final tokensA = normA.split(' ').where((w) => w.length >= 3).toList();
    final tokensB = normB.split(' ').where((w) => w.length >= 3).toList();
    if (tokensA.isEmpty || tokensB.isEmpty) return true;

    for (final a in tokensA) {
      for (final b in tokensB) {
        if (a == b || (a.length >= 4 && b.length >= 4 && _levenshtein(a, b) <= 1)) {
          return true;
        }
      }
    }
    return false;
  }

  static int _levenshtein(String s, String t) {
    if (s == t) return 0;
    if ((s.length - t.length).abs() > 2) return 3;
    final v0 = List<int>.generate(t.length + 1, (i) => i);
    final v1 = List<int>.filled(t.length + 1, 0);
    for (var i = 0; i < s.length; i++) {
      v1[0] = i + 1;
      for (var j = 0; j < t.length; j++) {
        final cost = s[i] == t[j] ? 0 : 1;
        v1[j + 1] = [v1[j] + 1, v0[j + 1] + 1, v0[j] + cost]
            .reduce((a, b) => a < b ? a : b);
      }
      for (var j = 0; j <= t.length; j++) {
        v0[j] = v1[j];
      }
    }
    return v0[t.length];
  }

  static String _stripAccents(String input) {
    const from = 'ÁÉÍÓÚÜÑáéíóúüñ';
    const to = 'AEIOUUNaeiouun';
    var out = input;
    for (var i = 0; i < from.length; i++) {
      out = out.replaceAll(from[i], to[i]);
    }
    return out;
  }

  static String _normalizeText(String input) {
    return _stripAccents(input)
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
