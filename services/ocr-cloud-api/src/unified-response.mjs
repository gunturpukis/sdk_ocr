/// Kontrak unified response — dipisah dari ocr-service supaya bisa
/// di-unit-test tanpa memuat model/onnxruntime (pure function, tanpa
/// dependency berat).
export function buildUnifiedSuccess({ rawText, confidence, processingTimeMs, engine = "paddle_ocr_medium" }) {
  return {
    success: true,
    message: "OCR success",
    meta: {
      source: "cloud",
      engine,
      processingTimeMs,
    },
    data: {
      documentType: "GENERIC", // parsing tipe dokumen dilakukan di client (ocr_core)
      confidence,
      rawText,
      fields: null,
    },
    error: null,
  };
}

export function buildUnifiedFailure({ code, detail, processingTimeMs, engine = "paddle_ocr_medium" }) {
  return {
    success: false,
    message: detail,
    meta: {
      source: "cloud",
      engine,
      processingTimeMs,
    },
    data: null,
    error: { code, detail },
  };
}

export function toUnifiedResponse(rawResult, processingTimeMs) {
  const minConfidence = Number(process.env.MIN_CONFIDENCE ?? 50);
  const confidence = (rawResult?.confidence ?? 0) * 100; // ppu-paddle-ocr pakai skala 0-1

  if (!rawResult?.text || confidence < minConfidence) {
    return buildUnifiedFailure({
      code: "LOW_CONFIDENCE_OR_NO_TEXT",
      detail: `Confidence ${confidence.toFixed(1)}% di bawah threshold ${minConfidence}%`,
      processingTimeMs,
    });
  }

  return buildUnifiedSuccess({
    rawText: rawResult.text,
    confidence,
    processingTimeMs,
  });
}
