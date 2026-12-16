import 'package:flutter_test/flutter_test.dart';
import 'package:ocr_core/ocr_core.dart';

void main() {
  group('OcrResult serialization', () {
    final result = OcrResult(
      success: true,
      source: OcrSource.onDevice,
      confidence: 91.5,
      rawText: 'NIK 3273010101990001\nNAMA BUDI',
      documentType: OcrDocumentType.idCard,
      fields: const {
        'nik': OcrField(value: '3273010101990001', confidence: 95, line: 0),
        'name': OcrField(value: 'BUDI', confidence: 70, line: 1),
      },
      boundingBoxes: const [
        OcrBoundingBox(field: 'nik', x: 10, y: 20, width: 100, height: 24),
        OcrBoundingBox(x: 10, y: 60, width: 120, height: 24),
      ],
      processingTimeMs: 123,
    );

    test('round-trip toJson → fromJson mempertahankan semua field', () {
      final decoded = OcrResult.fromJson(result.toJson());

      expect(decoded.success, isTrue);
      expect(decoded.source, OcrSource.onDevice);
      expect(decoded.confidence, 91.5);
      expect(decoded.rawText, result.rawText);
      expect(decoded.documentType, OcrDocumentType.idCard);
      expect(decoded.fields!['nik']!.value, '3273010101990001');
      expect(decoded.fields!['nik']!.line, 0);
      expect(decoded.boundingBoxes, hasLength(2));
      expect(decoded.boundingBoxes![0].field, 'nik');
      expect(decoded.boundingBoxes![0].width, 100);
      expect(decoded.boundingBoxes![1].field, isNull);
      expect(decoded.processingTimeMs, 123);
    });

    test('toJson tidak menyertakan fields/boundingBoxes kosong', () {
      const bare = OcrResult(
        success: false,
        source: OcrSource.cloud,
        confidence: 0,
        rawText: '',
        error: OcrError(code: 'X', detail: 'y'),
      );
      final json = bare.toJson();
      expect((json['data'] as Map).containsKey('fields'), isFalse);
      expect((json['data'] as Map).containsKey('boundingBoxes'), isFalse);
      expect(json['meta']['source'], 'cloud');
    });

    test('copyWith hanya mengganti field yang diberikan', () {
      final updated = result.copyWith(
        documentType: OcrDocumentType.generic,
        fields: const {},
      );

      expect(updated.documentType, OcrDocumentType.generic);
      expect(updated.fields, isEmpty);
      expect(updated.rawText, result.rawText);
      expect(updated.boundingBoxes, same(result.boundingBoxes));
    });
  });

  group('OcrBoundingBox', () {
    test('round-trip JSON mempertahankan field & koordinat', () {
      const box = OcrBoundingBox(field: 'name', x: 1.5, y: 2.5, width: 3, height: 4);
      final decoded = OcrBoundingBox.fromJson(box.toJson());

      expect(decoded.field, 'name');
      expect(decoded.x, 1.5);
      expect(decoded.height, 4);
    });

    test('copyWith bisa menambahkan field tanpa mengubah koordinat', () {
      const box = OcrBoundingBox(x: 5, y: 6, width: 7, height: 8);
      final withField = box.copyWith(field: 'nik');

      expect(withField.field, 'nik');
      expect(withField.x, 5);
      expect(box.field, isNull);
    });
  });
}
