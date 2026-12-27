import 'package:cerca_app/services/media_kyc_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MediaKycService.parseVenezuelanIdText', () {
    test('parses standard SAIME Venezuelan ID card', () {
      const sample = '''
REPÚBLICA BOLIVARIANA DE VENEZUELA
CÉDULA DE IDENTIDAD
V 30.851.791
APELLIDOS
GONZALEZ PEREZ
NOMBRES
HANDER JOSE
F. NACIMIENTO 15/08/2001
EDO. CIVIL SOLTERO
VENEZOLANO
''';
      final res = MediaKycService.parseVenezuelanIdText(sample);
      expect(res.cedulaPrefix, 'V');
      expect(res.cedulaNumber, '30851791');
      expect(res.firstNames, 'Hander Jose');
      expect(res.lastNames, 'Gonzalez Perez');
      expect(res.fullName, 'Hander Jose Gonzalez Perez');
      expect(MediaKycService.namesMatch('Hander Gonzalez', res.fullName), isTrue);
      expect(MediaKycService.namesMatch('Hander Gonzales', res.fullName), isTrue);
      expect(MediaKycService.namesMatch('Pedro Rodriguez', res.fullName), isFalse);
    });

    test('handles OCR digit confusions (O->0, S->5) and split V line', () {
      const sample = '''
REPUBLICA BOLIVARIANA DE VENEZUELA
V
25.1O3.S67
APELLID0S:
MARTINEZ LOPEZ
NOMBRES:
MARIA ELENA
12/04/1995
''';
      final res = MediaKycService.parseVenezuelanIdText(sample);
      expect(res.cedulaPrefix, 'V');
      expect(res.cedulaNumber, '25103567');
      expect(res.fullName, 'Maria Elena Martinez Lopez');
    });

    test('parses Extranjero (E) card with commas instead of dots', () {
      const sample = '''
CEDULA DE IDENTIDAD
E 81,234,567
EXTRANJERO
APELLIDOS
SILVA ROJAS
NOMBRES
CARLOS ALBERTO
''';
      final res = MediaKycService.parseVenezuelanIdText(sample);
      expect(res.cedulaPrefix, 'E');
      expect(res.cedulaNumber, '81234567');
      expect(res.fullName, 'Carlos Alberto Silva Rojas');
    });

    test('fallback when glare hides APELLIDOS/NOMBRES labels', () {
      const sample = '''
REPUBLICA BOLIVARIANA DE VENEZUELA
V 18 442 910
RODRIGUEZ GOMEZ
ANA SOFIA
VENEZOLANA
01/01/1990
''';
      final res = MediaKycService.parseVenezuelanIdText(sample);
      expect(res.cedulaPrefix, 'V');
      expect(res.cedulaNumber, '18442910');
      expect(res.fullName, 'Ana Sofia Rodriguez Gomez');
    });
  });
}
