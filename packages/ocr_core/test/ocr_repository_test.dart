import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ocr_core/ocr_core.dart';
import 'package:ocr_core/src/cloud/cloud_datasource.dart';
import 'package:ocr_core/src/ocr_repository.dart';

class _FakeEngine implements OcrEngine {
  _FakeEngine({this.result, this.throws = false});

  final OcrResult? result;
  final bool throws;
  int calls = 0;

  @override
  Future<void> initialize({
    void Function(double progress)? onModelDownloadProgress,
    void Function(int attempt, int maxAttempts)? onRetry,
  }) async {}

  @override
  Future<OcrResult> recognize(Uint8List imageBytes) async {
    calls++;
    if (throws) throw StateError('ort runtime mati');
    return result!;
  }

  @override
  Future<void> dispose() async {}
}

class _FakeCloud extends CloudDataSource {
  _FakeCloud(this.result) : super(baseUrl: 'http://localhost', apiKey: 'k');

  final OcrResult result;
  int calls = 0;

  @override
  Future<OcrResult> recognize(Uint8List imageBytes) async {
    calls++;
    return result;
  }
}

void main() {
  final image = Uint8List.fromList([1, 2, 3]);

  const ktpRawText = '''PROVINSI JAWA BARAT
NIK 3273010101990001
NAMA BUDI SETIAWAN
JENIS KELAMIN LAKI-LAKI GOL. DARAH O
KEWARGANEGARAAN WNI''';

  OcrResult onDevice({
    bool success = true,
    double confidence = 95,
    String text = ktpRawText,
    List<OcrBoundingBox>? boxes,
  }) =>
      OcrResult(
        success: success,
        source: OcrSource.onDevice,
        confidence: confidence,
        rawText: text,
        boundingBoxes: boxes,
      );

  OcrResult cloud({String text = 'INVOICE NO 123', double confidence = 97}) =>
      OcrResult(
        success: true,
        source: OcrSource.cloud,
        confidence: confidence,
        rawText: text,
      );

  group('OcrRepository.recognize enrichment', () {
    test('hasil on-device KTP diisi documentType, fields, dan field box',
        () async {
      final engine = _FakeEngine(
        result: onDevice(boxes: const [
          OcrBoundingBox(x: 0, y: 0, width: 100, height: 20),
          OcrBoundingBox(x: 0, y: 20, width: 100, height: 20),
        ]),
      );
      final cloudSource = _FakeCloud(cloud());
      final repo = OcrRepository(engine, cloudSource);
      await repo.initializeOnDevice();

      final result = await repo.recognize(image);

      expect(result.source, OcrSource.onDevice);
      expect(result.documentType, OcrDocumentType.idCard);
      expect(result.fields!['nik']!.value, '3273010101990001');
      expect(result.fields!['name']!.line, 2);
      // line 2 → box index 2 tidak ada, tapi line 0 (PROVINSI ...) tidak
      // punya field; pastikan box dengan line yang dikenal terisi.
      expect(result.boundingBoxes![1].field, 'nik');
      expect(cloudSource.calls, 0);
    });

    test('hasil cloud GENERIC tetap dianalisis & diparse client-side', () async {
      final engine = _FakeEngine(result: onDevice());
      final cloudSource = _FakeCloud(cloud(text: ktpRawText));
      final repo = OcrRepository(engine, cloudSource);

      final result = await repo.recognize(image, forceCloudOnly: true);

      expect(result.source, OcrSource.cloud);
      expect(result.documentType, OcrDocumentType.idCard);
      expect(result.fields!['nik']!.value, '3273010101990001');
    });

    test('dokumen non-KTP tetap GENERIC tanpa fields', () async {
      final engine = _FakeEngine(result: onDevice(text: 'INVOICE NO 123'));
      final repo = OcrRepository(engine, _FakeCloud(cloud()));
      await repo.initializeOnDevice();

      final result = await repo.recognize(image);

      expect(result.documentType, OcrDocumentType.generic);
      expect(result.fields, isNull);
    });

    test('fields yang sudah ada dari server tidak ditimpa', () async {
      final cloudResult = cloud(text: ktpRawText).copyWith(
        documentType: OcrDocumentType.idCard,
        fields: const {
          'nik': OcrField(value: 'SERVER-VALUE', confidence: 99, line: 0),
        },
      );
      final engine = _FakeEngine(result: onDevice());
      final repo = OcrRepository(engine, _FakeCloud(cloudResult));

      final result = await repo.recognize(image, forceCloudOnly: true);

      expect(result.fields!['nik']!.value, 'SERVER-VALUE');
    });

    test('NPWP terdeteksi dan diparse (flat fields)', () async {
      const npwpText = '''KEMENTERIAN KEUANGAN REPUBLIK INDONESIA
DIREKTORAT JENDERAL PAJAK
NPWP : 12.345.678.9-012.345
NAMA : BUDI SANTOSO
ALAMAT : JL. SUDIRMAN NO 1 JAKARTA
KPP PRATAMA JAKARTA SUDIRMAN''';
      final engine = _FakeEngine(result: onDevice());
      final cloudSource = _FakeCloud(cloud(text: npwpText));
      final repo = OcrRepository(engine, cloudSource);

      final result = await repo.recognize(image, forceCloudOnly: true);

      expect(result.documentType, OcrDocumentType.npwp);
      expect(result.fields!['npwp']!.value, '12.345.678.9-012.345');
      expect(result.fields!['name']!.value, 'BUDI SANTOSO');
      expect(result.toJson()['data']['fields']['npwp'], '12.345.678.9-012.345');
    });

    test('documentType hint memaksa parser NPWP', () async {
      // Teks ambigu/minim, tapi hint memaksa NPWP.
      const raw = 'NPWP 12.345.678.9-012.345\nNAMA BUDI SANTOSO';
      final engine = _FakeEngine(result: onDevice());
      final cloudSource = _FakeCloud(cloud(text: raw));
      final repo = OcrRepository(engine, cloudSource);

      final result = await repo.recognize(image, forceCloudOnly: true, documentType: OcrDocumentType.npwp);

      expect(result.documentType, OcrDocumentType.npwp);
      expect(result.fields!['npwp']!.value, '12.345.678.9-012.345');
    });
  });

  group('OcrRepository fallback resilience', () {
    test('confidence di bawah ambang → cloud', () async {
      final engine = _FakeEngine(result: onDevice(confidence: 60));
      final cloudSource = _FakeCloud(cloud());
      final repo = OcrRepository(engine, cloudSource);
      await repo.initializeOnDevice();

      final result = await repo.recognize(image);

      expect(result.source, OcrSource.cloud);
      expect(cloudSource.calls, 1);
    });

    test('engine melempar exception → cloud, bukan crash', () async {
      final engine = _FakeEngine(throws: true);
      final cloudSource = _FakeCloud(cloud());
      final repo = OcrRepository(engine, cloudSource);
      await repo.initializeOnDevice();

      final result = await repo.recognize(image);

      expect(result.source, OcrSource.cloud);
      expect(result.success, isTrue);
      expect(cloudSource.calls, 1);
    });

    test('hasil gagal dari engine → cloud', () async {
      final engine = _FakeEngine(
        result: const OcrResult(
          success: false,
          source: OcrSource.onDevice,
          confidence: 0,
          rawText: '',
          error: OcrError(code: 'NO_TEXT_DETECTED', detail: 'kosong'),
        ),
      );
      final cloudSource = _FakeCloud(cloud());
      final repo = OcrRepository(engine, cloudSource);
      await repo.initializeOnDevice();

      final result = await repo.recognize(image);
      expect(result.source, OcrSource.cloud);
    });
  });
}
