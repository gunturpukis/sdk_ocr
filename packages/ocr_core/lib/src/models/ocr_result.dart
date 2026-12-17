enum OcrSource { onDevice, cloud }

/// Tipe dokumen. Dipakai sebagai hasil deteksi dan juga sebagai hint parser.
enum OcrDocumentType { generic, idCard, passport, driverLicense, npwp }

class OcrField {
  final String value;
  final double confidence;

  /// Index baris (0-based) pada `rawText` tempat nilai ini diekstrak.
  /// Null kalau field didapat dari gabungan multi-baris (mis. alamat)
  /// atau dari fallback regex global (bukan match label per baris).
  final int? line;

  const OcrField({required this.value, required this.confidence, this.line});

  factory OcrField.fromJson(Map<String, dynamic> json) => OcrField(
        value: json['value'] as String,
        confidence: (json['confidence'] as num).toDouble(),
        line: json['line'] as int?,
      );

  Map<String, dynamic> toJson() => {
        'value': value,
        'confidence': confidence,
        if (line != null) 'line': line,
      };

  OcrField copyWith({String? value, double? confidence, int? line}) => OcrField(
        value: value ?? this.value,
        confidence: confidence ?? this.confidence,
        line: line ?? this.line,
      );
}

class OcrError {
  final String code;
  final String detail;

  const OcrError({required this.code, required this.detail});

  factory OcrError.fromJson(Map<String, dynamic> json) => OcrError(
        code: json['code'] as String,
        detail: json['detail'] as String,
      );

  Map<String, dynamic> toJson() => {'code': code, 'detail': detail};
}

class OcrBoundingBox {
  /// Nama field yang dipetakan ke box ini (mis. `nik`, `name`), kalau ada.
  final String? field;
  final double x;
  final double y;
  final double width;
  final double height;

  const OcrBoundingBox({
    this.field,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  factory OcrBoundingBox.fromJson(Map<String, dynamic> json) => OcrBoundingBox(
        field: json['field'] as String?,
        x: (json['x'] as num).toDouble(),
        y: (json['y'] as num).toDouble(),
        width: (json['width'] as num).toDouble(),
        height: (json['height'] as num).toDouble(),
      );

  Map<String, dynamic> toJson() => {
        if (field != null) 'field': field,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
      };

  OcrBoundingBox copyWith({
    String? field,
    double? x,
    double? y,
    double? width,
    double? height,
  }) =>
      OcrBoundingBox(
        field: field ?? this.field,
        x: x ?? this.x,
        y: y ?? this.y,
        width: width ?? this.width,
        height: height ?? this.height,
      );
}

/// Kontrak response unified — dipakai baik oleh hasil on-device (PaddleOCR)
/// maupun cloud fallback. Consumer SDK tidak perlu tahu sumbernya.
class OcrResult {
  final bool success;
  final OcrSource source;
  final double confidence; // skala 0-100, dinormalisasi lintas engine
  final String rawText;
  final OcrDocumentType documentType;
  final Map<String, OcrField>? fields;
  final List<OcrBoundingBox>? boundingBoxes;
  final OcrError? error;
  final int? processingTimeMs;

  const OcrResult({
    required this.success,
    required this.source,
    required this.confidence,
    required this.rawText,
    this.documentType = OcrDocumentType.generic,
    this.fields,
    this.boundingBoxes,
    this.error,
    this.processingTimeMs,
  });

  factory OcrResult.fromJson(Map<String, dynamic> json) {
    final data = json['data'] as Map<String, dynamic>?;
    final topConfidence = (data?['confidence'] as num?)?.toDouble() ?? 0;
    return OcrResult(
      success: json['success'] as bool,
      source: _sourceFromString(json['meta']?['source'] as String?),
      confidence: topConfidence,
      rawText: data?['rawText'] as String? ?? '',
      documentType: _documentTypeFromString(data?['documentType'] as String?),
      fields: (data?['fields'] as Map<String, dynamic>?)?.map(
        (k, v) => MapEntry(k, _fieldFromJson(v, topConfidence)),
      ),
      boundingBoxes: (data?['boundingBoxes'] as List?)
          ?.map((e) => OcrBoundingBox.fromJson(e as Map<String, dynamic>))
          .toList(),
      error: json['error'] != null
          ? OcrError.fromJson(json['error'] as Map<String, dynamic>)
          : null,
      processingTimeMs: json['meta']?['processingTimeMs'] as int?,
    );
  }

  static OcrField _fieldFromJson(dynamic v, double fallbackConfidence) {
    if (v is Map) {
      return OcrField.fromJson(Map<String, dynamic>.from(v));
    }
    // Format flat: "nik": "317..." (confidence pakai top-level).
    return OcrField(value: v?.toString() ?? '', confidence: fallbackConfidence);
  }

  Map<String, dynamic> toJson() => {
        'success': success,
        'data': {
          'confidence': confidence,
          'rawText': rawText,
          'documentType': _documentTypeToString(documentType),
          if (fields != null && fields!.isNotEmpty)
            // Format flat: { "nik": "317...", "name": "..." }.
            // Confidence pakai top-level `data.confidence` (bukan per-field).
            'fields': fields!.map((k, v) => MapEntry(k, v.value)),
          if (boundingBoxes != null && boundingBoxes!.isNotEmpty)
            'boundingBoxes': [for (final box in boundingBoxes!) box.toJson()],
        },
        'meta': {
          'source': source == OcrSource.cloud ? 'cloud' : 'onDevice',
          if (processingTimeMs != null) 'processingTimeMs': processingTimeMs,
        },
        if (error != null) 'error': error!.toJson(),
      };

  /// Salin hasil dengan sebagian field diganti — dipakai layer repository
  /// untuk memperkaya hasil engine (tipe dokumen, fields, bounding box)
  /// tanpa membangun ulang objek dari nol.
  OcrResult copyWith({
    bool? success,
    OcrSource? source,
    double? confidence,
    String? rawText,
    OcrDocumentType? documentType,
    Map<String, OcrField>? fields,
    List<OcrBoundingBox>? boundingBoxes,
    OcrError? error,
    int? processingTimeMs,
  }) =>
      OcrResult(
        success: success ?? this.success,
        source: source ?? this.source,
        confidence: confidence ?? this.confidence,
        rawText: rawText ?? this.rawText,
        documentType: documentType ?? this.documentType,
        fields: fields ?? this.fields,
        boundingBoxes: boundingBoxes ?? this.boundingBoxes,
        error: error ?? this.error,
        processingTimeMs: processingTimeMs ?? this.processingTimeMs,
      );

  static String _documentTypeToString(OcrDocumentType type) {
    switch (type) {
      case OcrDocumentType.idCard:
        return 'ID_CARD';
      case OcrDocumentType.npwp:
        return 'NPWP';
      case OcrDocumentType.passport:
        return 'PASSPORT';
      case OcrDocumentType.driverLicense:
        return 'DRIVER_LICENSE';
      case OcrDocumentType.generic:
        return 'GENERIC';
    }
  }

  static OcrSource _sourceFromString(String? value) =>
      value == 'cloud' ? OcrSource.cloud : OcrSource.onDevice;

  static OcrDocumentType _documentTypeFromString(String? value) {
    switch (value) {
      case 'ID_CARD':
        return OcrDocumentType.idCard;
      case 'NPWP':
        return OcrDocumentType.npwp;
      case 'PASSPORT':
        return OcrDocumentType.passport;
      case 'DRIVER_LICENSE':
        return OcrDocumentType.driverLicense;
      default:
        return OcrDocumentType.generic;
    }
  }
}
