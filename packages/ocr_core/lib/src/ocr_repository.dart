import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'cloud/cloud_datasource.dart';
import 'doc_parser/document_analyzer.dart';
import 'doc_parser/document_parser.dart';
import 'doc_parser/npwp_parser.dart';
import 'engine/ocr_engine.dart';
import 'models/ocr_result.dart';

/// Kebijakan routing hybrid: gambar besar & padat teks dikenal paling
/// lambat DAN paling tidak akurat di jalur on-device (WASM single-thread,
/// hasil benchmark), jadi lebih menguntungkan langsung cloud-first.
class CloudFirstPolicy {
  final bool enabled;
  final int maxOnDeviceSide;

  const CloudFirstPolicy({
    this.enabled = false,
    this.maxOnDeviceSide = 1000,
  });

  ///true kalau gambar harus dirouting cloud-first berdasarkan
  /// dimensi header gambar (peek murah, tanpa full decode).
  bool shouldRouteCloudFirst(Uint8List imageBytes) {
    if (!enabled) return false;
    final dims = _peekDimensions(imageBytes);
    if (dims == null) return false; // format tak dikenal → biarkan on-device
    final longSide = math.max(dims.$1, dims.$2);
    return longSide > maxOnDeviceSide;
  }

  /// Baca dimensi dari header gambar tanpa decode penuh.
  static (int, int)? _peekDimensions(Uint8List bytes) {
    try {
      final decoder = img.findDecoderForData(bytes);
      if (decoder == null) return null;
      final info = decoder.startDecode(bytes);
      if (info == null) return null;
      return (info.width, info.height);
    } catch (_) {
      return null;
    }
  }
}

class OcrRepository {
  final OcrEngine _onDevice;
  final CloudDataSource _cloud;
  final double confidenceThreshold;
  final CloudFirstPolicy cloudFirstPolicy;
  final void Function(String message)? logger;

  bool _onDeviceReady = false;

  OcrRepository(
    this._onDevice,
    this._cloud, {
    this.confidenceThreshold = 85.0,
    this.cloudFirstPolicy = const CloudFirstPolicy(),
    this.logger,
  });

  bool get isOnDeviceReady => _onDeviceReady;

  Future<void> initializeOnDevice({
    void Function(double progress)? onModelDownloadProgress,
    void Function(int attempt, int maxAttempts)? onRetry,
  }) async {
    await _onDevice.initialize(
      onModelDownloadProgress: onModelDownloadProgress,
      onRetry: onRetry,
    );
    _onDeviceReady = true;
  }

  /// [forceCloudOnly] di-pass eksplisit dari OcrClient (bukan baca state
  /// global di sini) supaya OcrRepository gampang di-unit-test — cukup
  /// inject true/false langsung tanpa perlu mock proses initializeOnDevice()
  /// yang async dan ada network call.
  ///
  /// [documentType] = flag/hint parser. Jika diisi, parser yang dipakai
  /// dipaksa sesuai tipe (mis. KTP/NPWP). Jika null, tipe dideteksi otomatis
  /// dari teks OCR.
  Future<OcrResult> recognize(
    Uint8List imageBytes, {
    bool forceCloudOnly = false,
    OcrDocumentType? documentType,
  }) async {
    if (forceCloudOnly ||
        !_onDeviceReady ||
        cloudFirstPolicy.shouldRouteCloudFirst(imageBytes)) {
      return _enrich(await _cloud.recognize(imageBytes), documentType: documentType);
    }

    OcrResult onDeviceResult;
    try {
      onDeviceResult = await _onDevice.recognize(imageBytes);
    } catch (e) {
      // Engine bisa melempar (bukan mengembalikan OcrResult gagal) untuk
      // error runtime ort/WASM — jangan biarkan scan mati, cloud masih bisa.
      logger?.call('on-device melempar exception ($e) → fallback ke cloud');
      return _enrich(await _cloud.recognize(imageBytes), documentType: documentType);
    }

    if (onDeviceResult.success && onDeviceResult.confidence >= confidenceThreshold) {
      return _enrich(onDeviceResult, documentType: documentType);
    }

    logger?.call(
      'on-device gagal (code=${onDeviceResult.error?.code}, detail=${onDeviceResult.error?.detail}, '
      'success=${onDeviceResult.success}, confidence=${onDeviceResult.confidence.toStringAsFixed(1)}) '
      '→ fallback ke cloud',
    );
    return _enrich(await _cloud.recognize(imageBytes), documentType: documentType);
  }

  /// Perkaya hasil engine: deteksi tipe dokumen + parse field (KTP/NPWP) +
  /// tempelkan nama field ke bounding box. Server cloud tetap mengirim
  /// `GENERIC` tanpa fields, jadi keputusan parsing ada di client. Aman
  /// dipanggil untuk hasil gagal / teks kosong (dikembalikan apa adanya).
  OcrResult _enrich(OcrResult result, {OcrDocumentType? documentType}) {
    if (!result.success || result.rawText.trim().isEmpty) return result;

    final analysis = DocumentAnalyzer.analyze(result.rawText);
    final detected = analysis.isGeneric ? result.documentType : analysis.type;
    final type = (documentType != null && documentType != OcrDocumentType.generic)
        ? documentType
        : detected;

    Map<String, OcrField>? fields;
    if (result.fields != null && result.fields!.isNotEmpty) {
      // Hasil yang sudah punya fields (mis. server di masa depan) menang.
      fields = result.fields;
    } else if (type == OcrDocumentType.idCard) {
      final parsed = KtpParser.parse(result.rawText).toOcrFields();
      fields = parsed.isEmpty ? null : parsed;
    } else if (type == OcrDocumentType.npwp) {
      final parsed = NpwpParser.parseToJson(result.rawText);
      fields = parsed.isEmpty
          ? null
          : parsed.map((k, v) => MapEntry(k, OcrField(value: v, confidence: result.confidence)));
    }

    if (!analysis.isGeneric) {
      logger?.call(
        'document analyzer: ${analysis.type.name} '
        '(confidence=${analysis.confidence.toStringAsFixed(2)}, '
        'keyword=${analysis.matchedKeywords.join(", ")})',
      );
    }
    if (documentType != null && documentType != OcrDocumentType.generic) {
      logger?.call('document parser hint: ${documentType.name}');
    }

    return result.copyWith(
      documentType: type,
      fields: fields,
      boundingBoxes: _attachFieldNames(result.boundingBoxes, fields),
    );
  }

  /// Isi `OcrBoundingBox.field` dari `OcrField.line` — menghubungkan tiap
  /// field hasil parser ke box baris tempat nilainya diekstrak.
  static List<OcrBoundingBox>? _attachFieldNames(
    List<OcrBoundingBox>? boxes,
    Map<String, OcrField>? fields,
  ) {
    if (boxes == null || boxes.isEmpty || fields == null || fields.isEmpty) {
      return boxes;
    }

    final fieldByLine = <int, String>{};
    fields.forEach((key, value) {
      final line = value.line;
      if (line != null) fieldByLine.putIfAbsent(line, () => key);
    });
    if (fieldByLine.isEmpty) return boxes;

    return [
      for (var i = 0; i < boxes.length; i++)
        fieldByLine.containsKey(i)
            ? boxes[i].copyWith(field: fieldByLine[i])
            : boxes[i],
    ];
  }

  Future<void> dispose() => _onDevice.dispose();
}
