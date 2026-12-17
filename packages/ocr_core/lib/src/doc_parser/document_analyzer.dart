import '../models/ocr_result.dart';

/// Hasil analisis tipe dokumen dari teks OCR mentah.
class DocumentAnalysis {
  final OcrDocumentType type;

  /// Skor keyakinan 0-1 — murni dari jumlah kata kunci yang cocok,
  /// bukan confidence OCR.
  final double confidence;

  /// Kata kunci yang benar-benar ditemukan (untuk logging/debug).
  final List<String> matchedKeywords;

  const DocumentAnalysis({
    required this.type,
    required this.confidence,
    this.matchedKeywords = const [],
  });

  bool get isGeneric => type == OcrDocumentType.generic;
  bool get isIdCard => type == OcrDocumentType.idCard;
  bool get isNpwp => type == OcrDocumentType.npwp;

  @override
  String toString() =>
      'DocumentAnalysis(type=$type, confidence=${confidence.toStringAsFixed(2)}, '
      'matched=${matchedKeywords.length})';
}

/// Deteksi tipe dokumen berbasis kata kunci — sengaja client-side: server
/// cloud tetap mengembalikan `GENERIC`, jadi consumer (web/mobile) selalu
/// mendapat tipe & fields yang sama tanpa menambah beban server.
///
/// Ambang: minimal 2 kata kunci kuat harus cocok supaya satu kata seperti
/// "NIK" di dokumen lain tidak langsung dianggap KTP.
class DocumentAnalyzer {
  static const _idCardKeywords = [
    'NIK',
    'TEMPAT/TGL LAHIR',
    'TEMPAT TGL LAHIR',
    'TEMPAT, TGL LAHIR',
    'JENIS KELAMIN',
    'GOL. DARAH',
    'GOLONGAN DARAH',
    'STATUS PERKAWINAN',
    'KEWARGANEGARAAN',
    'BERLAKU HINGGA',
    'PROVINSI',
    'KEL/DESA',
    'KECAMATAN',
  ];

  static const _passportKeywords = [
    'PASSPORT',
    'PASPOR',
    'REPUBLIK INDONESIA',
    'SURAT PERJALANAN',
    'PLACE OF BIRTH',
    'DATE OF EXPIRY',
  ];

  static const _driverLicenseKeywords = [
    'SURAT IZIN MENGEMUDI',
    'SIM A',
    'SIM B',
    'SIM C',
    'DRIVING LICENSE',
    "DRIVER'S LICENSE",
  ];

  static const _npwpKeywords = [
    'NPWP',
    'NOMOR POKOK WAJIB PAJAK',
    'NAMA WAJIB PAJAK',
    'ALAMAT WAJIB PAJAK',
    'KPP',
    'KANTOR PELAYANAN PAJAK PRATAMA',
  ];

  static const _minKeywordMatches = 2;

  static DocumentAnalysis analyze(String rawText) {
    if (rawText.trim().isEmpty) {
      return const DocumentAnalysis(
        type: OcrDocumentType.generic,
        confidence: 0,
      );
    }

    // Normalisasi ringan: OCR kerap menghasilkan spasi/tanda baca liar.
    final normalized = rawText
        .toUpperCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('TEMPAT / TGL LAHIR', 'TEMPAT/TGL LAHIR');

    final candidates = <(OcrDocumentType, List<String>)>[
      // NPWP lebih spesifik dari KTP: NPWP baru memakai NIK 16 digit dan
      // mengandung label 'NIK', jadi didahulukan agar tidak kalah votes.
      (OcrDocumentType.npwp, _npwpKeywords),
      (OcrDocumentType.idCard, _idCardKeywords),
      (OcrDocumentType.passport, _passportKeywords),
      (OcrDocumentType.driverLicense, _driverLicenseKeywords),
    ];

    OcrDocumentType bestType = OcrDocumentType.generic;
    List<String> bestMatches = const [];
    for (final (type, keywords) in candidates) {
      final matches = [
        for (final keyword in keywords)
          if (normalized.contains(keyword)) keyword,
      ];
      // Kata 'NPWP' adalah sinyal kuat & spesifik. Kalau ada, langsung
      // menang agar kartu NPWP (yang juga memuat NIK) tidak terkalahkan
      // oleh jumlah keyword KTP.
      final isStrongNpwp =
          type == OcrDocumentType.npwp && normalized.contains('NPWP');
      if (isStrongNpwp || matches.length > bestMatches.length) {
        bestType = type;
        bestMatches = matches;
      }
    }

    final hasStrongNpwpSignal = bestType == OcrDocumentType.npwp &&
        (normalized.contains('NPWP') ||
            RegExp(r'\b\d{2}[.\s-]?\d{3}[.\s-]?\d{3}[.\s-]?\d[.\s-]?\d{3}[.\s-]?\d{3}\b')
                .hasMatch(normalized));

    if (bestType == OcrDocumentType.generic ||
        (bestMatches.length < _minKeywordMatches && !hasStrongNpwpSignal)) {
      return DocumentAnalysis(
        type: hasStrongNpwpSignal ? OcrDocumentType.npwp : OcrDocumentType.generic,
        confidence: bestMatches.length / _minKeywordMatches * 0.3,
        matchedKeywords: bestMatches,
      );
    }

    // 2 kata kunci → 0.6, 3 → 0.75, 4 → 0.9, 5+ → 1.0.
    final confidence =
        (0.45 + 0.15 * bestMatches.length).clamp(0.0, 1.0).toDouble();
    return DocumentAnalysis(
      type: bestType,
      confidence: confidence,
      matchedKeywords: bestMatches,
    );
  }
}
