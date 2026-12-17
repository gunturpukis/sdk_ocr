import 'package:flutter_test/flutter_test.dart';
import 'package:ocr_core/ocr_core.dart';

void main() {
  group('NpwpParser.parse', () {
    test('ekstrak NPWP format lama 15 digit', () {
      const raw = '''
KEMENTERIAN KEUANGAN REPUBLIK INDONESIA
DIREKTORAT JENDERAL PAJAK
NPWP : 12.345.678.9-012.345
NAMA : BUDI SANTOSO
ALAMAT : JL. SUDIRMAN NO 1 JAKARTA
KPP PRATAMA JAKARTA SUDIRMAN
''';

      final fields = NpwpParser.parse(raw);
      expect(fields.npwp, '12.345.678.9-012.345');
      expect(fields.name, 'BUDI SANTOSO');
      expect(fields.address, 'JL. SUDIRMAN NO 1 JAKARTA');
      expect(fields.kpp, contains('JAKARTA'));
    });

    test('ekstrak NPWP baru (NIK 16 digit) saat label NPWP tidak ada', () {
      const raw = '''
NPWP
NIK 3171234567890123
NAMA MIRA SETIAWAN
''';

      final fields = NpwpParser.parse(raw);
      expect(fields.npwp, '3171234567890123');
      expect(fields.nik, '3171234567890123');
      expect(fields.name, 'MIRA SETIAWAN');
    });

    test('parseToJson() menghasilkan JSON flat', () {
      const raw = 'NPWP 12.345.678.9-012.345\nNAMA BUDI SANTOSO';
      final json = NpwpParser.parseToJson(raw);
      expect(json, {
        'npwp': '12.345.678.9-012.345',
        'name': 'BUDI SANTOSO',
      });
    });

    test('ekstrak layout tanpa label NAMA/ALAMAT + registeredDate typo OCR', () {
      const raw = '''
KEMENTERIAN KEUANGAN REPUBLIK INDONESIA
DIREKTORAT JENDERAL PAJAK
NPWP :99.999.999.9-999.000
BUM DESA MAJU JAYA SUKSES
NIK:3223132501920001
JALAN ASPAL KERAS PINGGIR JALAN NO 923
UTAN KAYU UTARA, MATRAMAN, JAKARTA TIMUR
DOL TEMDAPTAR:''';
      final json = NpwpParser.parseToJson(raw);
      expect(json['npwp'], '99.999.999.9-999.000');
      expect(json['name'], 'BUM DESA MAJU JAYA SUKSES');
      expect(json['nik'], '3223132501920001');
      expect(json['address'], contains('JALAN ASPAL KERAS'));
      expect(json['address'], contains('JAKARTA TIMUR'));
      expect(json.containsKey('registeredDate'), isFalse);
    });

    test('ekstrak TGL TERDAFTAR', () {
      const raw = '''
DIREKTORAT JENDERAL PAJAK
NPWP:09.254.294.3-407.000
KOJIB
JL.GATOT SUBROTO KAV.40-42
SELONG-KEBAYORAN BARU
JAKARTA SELATAN-DKI JAKARTA
TGL TERDAFTAR: 10-12-2000''';
      final json = NpwpParser.parseToJson(raw);
      expect(json['npwp'], '09.254.294.3-407.000');
      expect(json['name'], 'KOJIB');
      expect(json['registeredDate'], '10-12-2000');
      expect(json['address'], contains('GATOT SUBROTO'));
    });
  });

  group('DocumentAnalyzer NPWP', () {
    test('mendeteksi kartu NPWP', () {
      const raw = '''
KEMENTERIAN KEUANGAN
DIREKTORAT JENDERAL PAJAK
NPWP 12.345.678.9-012.345
NAMA WAJIB PAJAK BUDI SANTOSO
KPP PRATAMA JAKARTA
''';
      final analysis = DocumentAnalyzer.analyze(raw);
      expect(analysis.type, OcrDocumentType.npwp);
      expect(analysis.isNpwp, isTrue);
    });
  });
}
