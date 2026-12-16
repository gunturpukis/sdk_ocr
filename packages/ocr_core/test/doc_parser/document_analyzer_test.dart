import 'package:flutter_test/flutter_test.dart';
import 'package:ocr_core/ocr_core.dart';

void main() {
  group('DocumentAnalyzer.analyze', () {
    const ktpText = '''PROVINSI JAWA BARAT
KOTA BANDUNG
NIK 3273010101990001
NAMA BUDI SETIAWAN
TEMPAT/TGL LAHIR BANDUNG, 01-01-1999
JENIS KELAMIN LAKI-LAKI GOL. DARAH O
KEWARGANEGARAAN WNI
BERLAKU HINGGA SEUMUR HIDUP''';

    test('mendeteksi KTP dari beberapa kata kunci kuat', () {
      final analysis = DocumentAnalyzer.analyze(ktpText);

      expect(analysis.type, OcrDocumentType.idCard);
      expect(analysis.isIdCard, isTrue);
      expect(analysis.confidence, greaterThan(0.5));
      expect(analysis.matchedKeywords, contains('NIK'));
    });

    test('toleran terhadap spasi/tanda baca liar hasil OCR', () {
      final analysis = DocumentAnalyzer.analyze(
        'PROVINSI JAWA   BARAT\nNIK : 3273010101990001\n'
        'TEMPAT / TGL LAHIR BANDUNG',
      );
      expect(analysis.type, OcrDocumentType.idCard);
    });

    test('satu kata kunci saja tidak cukup → GENERIC', () {
      final analysis = DocumentAnalyzer.analyze('Mohon isi NIK Anda di formulir');
      expect(analysis.type, OcrDocumentType.generic);
    });

    test('mendeteksi paspor', () {
      final analysis = DocumentAnalyzer.analyze(
        'REPUBLIK INDONESIA\nPASSPORT\nPLACE OF BIRTH JAKARTA\nDATE OF EXPIRY 2030',
      );
      expect(analysis.type, OcrDocumentType.passport);
    });

    test('mendeteksi SIM', () {
      final analysis = DocumentAnalyzer.analyze(
        'SURAT IZIN MENGEMUDI\nSIM A\nNOMOR SIM 1234',
      );
      expect(analysis.type, OcrDocumentType.driverLicense);
    });

    test('teks kosong / acak → GENERIC tanpa exception', () {
      expect(DocumentAnalyzer.analyze('').type, OcrDocumentType.generic);
      expect(DocumentAnalyzer.analyze('lorem ipsum dolor').type,
          OcrDocumentType.generic);
    });
  });
}
