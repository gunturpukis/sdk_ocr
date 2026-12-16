import { createHash, timingSafeEqual } from "crypto";

/// Daftar API key aktif. `OCR_API_KEYS` (comma-separated) memungkinkan
/// rotasi bertahap: key lama & baru berlaku bersamaan, lalu key lama
/// dihapus dari env setelah semua klien pindah. `OCR_API_KEY` lama tetap
/// didukung supaya deployment existing tidak langsung rusak.
export function getConfiguredKeys(env = process.env) {
  const raw = [env.OCR_API_KEYS ?? "", env.OCR_API_KEY ?? ""]
    .join(",")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
  return [...new Set(raw)];
}

function safeEqual(a, b) {
  const bufA = Buffer.from(a);
  const bufB = Buffer.from(b);
  if (bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

/// ID non-rahasia untuk log — SHA-256 key dipotong 8 char, tidak bisa
/// dipakai balik untuk menebak key asli.
function keyIdOf(key) {
  return createHash("sha256").update(key).digest("hex").slice(0, 8);
}

export function authMiddleware(req, res, next) {
  const authHeader = req.headers.authorization ?? "";
  const providedKey = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : null;
  const configuredKeys = getConfiguredKeys();

  // Fail closed: kalau server tidak punya key sama sekali, jangan izinkan
  // request apa pun (jangan diam-diam terbuka).
  if (configuredKeys.length === 0) {
    return res.status(500).json({
      success: false,
      message: "Server misconfigured",
      meta: { source: "cloud" },
      data: null,
      error: {
        code: "SERVER_MISCONFIGURED",
        detail: "OCR_API_KEYS/OCR_API_KEY belum diset di server",
      },
    });
  }

  const matched = providedKey
    ? configuredKeys.find((key) => safeEqual(providedKey, key))
    : undefined;

  if (!matched) {
    // Kontrak error sama persis seperti unified response yang sudah
    // disepakati di ocr_core — supaya CloudDataSource di Flutter bisa
    // parse error ini sama seperti error lainnya, bukan cuma HTTP 401 polos.
    return res.status(401).json({
      success: false,
      message: "Unauthorized",
      meta: { source: "cloud" },
      data: null,
      error: { code: "INVALID_API_KEY", detail: "API key tidak valid atau tidak disertakan" },
    });
  }

  req.apiKeyId = keyIdOf(matched);
  next();
}
