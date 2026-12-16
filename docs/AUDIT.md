# Audit Proyek — OCR SDK Monorepo

Tanggal: 15 September 2026 · Scope: seluruh repo (`packages/*`, `web-sdk-bridge`,
`apps/web_host`, `services/ocr-cloud-api`, `examples/*`, CI, docs).

> **Update 23 November 2026 — Fase 2 (hasil terstruktur) + Fase 3 (resilience
> & cloud) + Fase 4 (testing/CI).** Selesai: `OcrResult.copyWith` +
> serialisasi `boundingBoxes`; `DocumentAnalyzer` (deteksi tipe via kata kunci)
> dan `KtpParser` di-wire ke `OcrRepository.recognize` untuk hasil on-device
> **dan** cloud; `PaddleOcrEngine` mengisi `OcrBoundingBox` per baris;
> fallback cloud saat engine melempar exception; retry fetch web untuk error
> jaringan non-`OcrModelException`; cache dictionary; cloud API kini multi-key
> (`OCR_API_KEYS`), rate-limit Map dibersihkan (tanpa memory leak), logging
> per-request; unit test baru untuk analyzer/serialisasi/repository, bridge
> (origin/timeout), dan cloud API; CI menambah job Flutter `analyze`+`test`
> serta job cloud API. Keputusan tetap: parsing dokumen **client-side**
> (server cloud mengembalikan `GENERIC`).
>
> **Update 18 November 2026 — Fase 0 (hygiene) + Fase 1 (keamanan/config).**
> Selesai: self-dependency `web-sdk-bridge` dihapus; dependency `apps/web_host`
> dilengkapi; demo memakai path relatif; artefak build/logs di-untrack; dead
> code `_GalleryButton` dihapus; hardcoded `localhost:9090` diganti ort
> self-host relatif (`tool/fetch_ort.mjs`); host kini memvalidasi origin
> `postMessage` dan membalas hanya ke origin parent (`hostOrigin`); 5 analyzer
> warning lama di `ocr_core` dibersihkan. Lihat catatan per-item di bawah.

---

## 1. Ringkasan

| Area | Status | Catatan |
|---|---|---|
| Arsitektur & pemisahan layer | ✅ **Kuat** | Kontrak respons terpadu konsisten di Dart/JS/Node |
| Jalur Web (on-device + cloud) | ✅ **Teruji live** | 31 unit test + verifikasi E2E di browser |
| Jalur Mobile (Flutter) | ⚠️ **Belum terverifikasi** | Tidak pernah dijalankan di perangkat iOS/Android asli |
| Web SDK (npm) | ✅ **Siap rilis** | Scoped package, MIT, CI unit test bridge, changesets — tinggal `npm publish` |
| Cloud API | ✅ layak MVP+ | Multi-key + rotasi, rate-limit tanpa leak memory, logging per-request; limiter masih in-memory (belum Redis) |
| Keamanan | ✅ solid untuk produksi | postMessage tervalidasi origin, pola proxy auth benar |
| Dokumentasi | ✅ Diperbarui | README akar & AUDIT disegarkan; PROGRESS mencatat per fase |

**Kesimpulan:** fondasi produksi yang layak. Jalur web adalah yang paling matang;
jalur mobile adalah utang verifikasi terbesar (bukan utang desain — arsitekturnya sudah benar).

---

## 2. Yang ditemukan kuat

1. **Kontrak `OcrResult` seragam di semua lapisan.** Bentuk respons
   `{ success, data: { confidence, rawText, documentType, fields }, meta: { source, processingTimeMs }, error: { code, detail } }`
   identik di `ocr_core` (Dart), `web-sdk-bridge` (TS), dan `services/ocr-cloud-api`
   (Node) — termasuk error 401/429 yang mengembalikan kontrak yang sama, sehingga
   client Flutter bisa mengurai kegagalan cloud seperti respons normal.
2. **Conditional export bersih.** `ModelManager`, `InferenceSession`,
   `LocalTextReader` semuanya memakai conditional export `dart.library.io` /
   `dart.library.html` — `dart:io` tidak pernah bocor ke build web.
3. **Mesin web benar-benar tervalidasi.** 31/31 unit test (`ocr_core`), plus
   verifikasi live end-to-end: normalisasi input memperbaiki 300-dpi scan dari
   keyakinan 62 → 99–100, batched recognition dikonfirmasi aktif
   (`24 strip → 3 panggilan ort`), dan fallback cloud terlog dengan alasannya.
4. **Keamanan jembatan dipikirkan serius.** `OcrScannerBridge` mengirim pesan
   keluar dengan `targetOrigin` persis origin iframe dan memvalidasi
   `event.origin` + `event.source` untuk pesan masuk; URL iframe divalidasi
   sejak constructor.
5. **Pola auth yang benar terdokumentasi.** API key tidak pernah dibundel di
   produksi — pola proxy same-origin (menyuntikkan `Authorization` di server)
   contoh Route Handler Next.js-nya sudah ada di README package.
6. **Cloud API pertahanan dasar lengkap:** CORS diizinkan pada origin *iframe*
   (bukan origin host — penjelasannya benar dan sesuai cara request benar-benar
   mengalir), rate limit 30 req/menit/IP, batas upload 10 MB, model pre-load saat startup.
7. **Rilis npm siap:** scoped `@gunturpukis/ocr-scanner-react`, MIT, `files: dist`,
   `publishConfig.access`, CI typecheck + pack-smoke, rilis berbasis tag dengan
   provenance + pemeriksaan kesesuaian tag↔versi, changesets terpasang.

---

## 3. Celah & risiko (urutan prioritas)

### P1 — Jalur mobile belum pernah dieksekusi di perangkat
`inference_session_mobile.dart` ditulis terhadap API `flutter_onnxruntime`
(`createSession`, `OrtValue.fromList`, `asFlattenedList`) **tanpa pernah
dikompilasi ke iOS/Android**. `OcrScanScreen` (kamera + overlay + badge) juga
belum pernah dirender di perangkat. Izin kamera (iOS `NSCameraUsageDescription`,
Android `CAMERA`) belum dikonfigurasi di mana pun — dan memang belum ada
aplikasi Flutter contoh di repo. **Aksi:** buat `examples/flutter_app` minimal,
jalankan di perangkat asli, cocokkan API `flutter_onnxruntime` yang sebenarnya.
(Panduan langkah demi langkah: `docs/guides/MOBILE.md`.)

### P2 — README akar menyatakan klaim basi
Menyatakan "belum pernah di-compile" dan "belum ada unit test sama sekali" —
keduanya sekarang salah (semuanya terkompilasi, 31 test lolos, jalur web
terverifikasi live). **Aksi:** selesai — README telah ditulis ulang dan
menautkan dokumen panduan ini.

### P3 — Keterbatasan detektor yang terdokumentasi (keterbatasan yang diketahui)
`DetectionPostprocessor` memakai sumbu-sejajar (axis-aligned) box, bukan
rotated-rect + unclip ala PaddleOCR asli. Dokumen miring/berotasi masih lemah.
Kotak (box) yang digabung dalam satu baris + pemisahan strip (strip splitting)
sudah memperbaiki dokumen padat, tapi rotasi besar tetap celah akurasi. **Aksi:**
jika kasus nyata banyak dokumen miring, implementasikan unclip (pyclipper) +
estimasi sudut.

### P4 — Cloud API masih MVP+ (sebagian selesai 23 Nov 2026)
✅ Multi-key (`OCR_API_KEYS`, comma-separated) dengan perbandingan
`timingSafeEqual`, jadi rotasi key bisa tanpa downtime. ✅ Rate-limit Map
sekarang dibersihkan saat melewati ambang (tidak lagi bocor memory per IP),
plus `Retry-After` pada 429. ✅ Logging per-request (request id, status,
durasi, IP, id key ter-hash — key asli tidak pernah ditulis). ✅ Unit test
`unified-response` + auth.

Sisa: limiter masih **in-memory** (hilang saat restart / per-instance) dan
belum ada key per-klien dengan kuota. **Aksi sebelum skala:** limiter
Redis-based, key per-klien, test endpoint end-to-end di CI.

### P5 — URL dev menempel di konfigurasi host — ✅ **Selesai (18 Nov 2026)**
`apps/web_host/web/index.html` kini memuat ort dari path **relatif** `ort/`
(`wasmPaths: 'ort/'`, `<script src="ort/ort.min.js">`). Folder `web/ort/`
diisi sekali lewat `node apps/web_host/tool/fetch_ort.mjs` (gitignored) dan
ikut ter-bundle oleh `flutter build web`, sehingga sub-path/HTTPS-safe tanpa
URL dev hardcoded.

### P6 — CI belum mencakup Flutter — ✅ **Selesai (23 Nov 2026)**
`.github/workflows/ci.yml` kini punya job `flutter` (`flutter analyze` untuk
`ocr_core`, `ocr_ui`, `web_host` + `flutter test` untuk `ocr_core`), job
`cloud-api` (`node --test`), dan job web SDK menjalankan unit test bridge
selain typecheck + pack smoke. Path filter mencakup `packages/**` dan
`apps/**`.

### P7 — Hal kecil yang rapi — ✅ **Sebagian selesai (18 Nov 2026)**
- ~~`ocr_core`: 5 analyzer warning lama~~ — selesai, `flutter analyze` bersih.
- ~~`ocr_ui`: `_GalleryButton` tidak terpakai~~ — selesai, dihapus bersama
  method `_pickFromGallery` dan dependency `image`/`image_picker` yang jadi
  tak terpakai.
- Tarball demo + `models-cache/bench/` sudah tidak ter-commit; artefak lain
  (`.dart_tool/`, `dist/`, `*.tgz`, `.freebuff/*.log`) kini di-untrack dan
  di-gitignore.

---

## 4. Verifikasi yang dijalankan saat audit

> **Verifikasi 23 November 2026 (Fase 2–4):** `flutter analyze` bersih dan
> `flutter test` **49/49 lolos** di `ocr_core`; `npm test` bridge **7/7**
> (origin palsu diabaikan, timeout, close, double-open); `npm test` cloud API
> **7/7** (kontrak unified, multi-key, fail-closed). Verifikasi manual browser
> untuk scan normal + handshake origin dicatat di `docs/PROGRESS.md`.

- `flutter analyze` + `flutter test` — `ocr_core`: **31/31 lolos**, 5 warning lama.
- `flutter analyze` — `ocr_ui`: 2 warning (kosmetik, daftar di atas).
- `web-sdk-bridge` `tsc --noEmit` — bersih.
- Smoke server: :8080 (release host), :5173 (demo), :9090 (models + dict, MIME benar),
  :3000 (`/health` 200) — semua hidup. Ort web kini self-host relatif di
  `apps/web_host/web/ort/` (lihat P5).
- Scan E2E lewat cloud terverifikasi: sukses, keyakinan 96.9% (sintetis) dan
  99.1% (dokumen SKCK nyata).

---

## 5. Panduan pemakaian SDK (tautan)

| Platform | Dokumen |
|---|---|
| Flutter mobile (iOS/Android) | [`docs/guides/MOBILE.md`](guides/MOBILE.md) |
| React (Vite/CRA) | [`docs/guides/REACT.md`](guides/REACT.md) |
| Next.js (App Router) | [`docs/guides/NEXTJS.md`](guides/NEXTJS.md) |
| Vue 3 | [`docs/guides/VUE.md`](guides/VUE.md) |
