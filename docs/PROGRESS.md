# Progress — SDK OCR

Log eksekusi per fase. Dokumen audit lengkap ada di [`AUDIT.md`](AUDIT.md).

---

## Fase 0 — Hygiene ✅ (18 Nov 2026)

- [x] Hapus self-dependency `@gunturpukis/ocr-scanner-react` dari
      `web-sdk-bridge/package.json`; tambah `prepare: npm run build`;
      regenerasi `package-lock.json`.
- [x] Lengkapi dependency `apps/web_host/pubspec.yaml`: `camera`, `image`,
      `image_picker`, `http`, `flutter_lints`.
- [x] Demo React portabel: dependency `file:../../web-sdk-bridge`
      (bukan path absolut); skrip `sdk:tarball`/`sdk:registry` pakai path relatif.
- [x] Untrack artefak & rapikan `.gitignore`: `.dart_tool/`, `dist/`, `*.tgz`,
      `.freebuff/*.log`, `.flutter-plugins-dependencies`,
      `apps/web_host/web/ort/`. `pubspec.lock` tetap ter-track.
- [x] Hapus dead code `_GalleryButton` + `_pickFromGallery` dan dependency
      `image`/`image_picker` yang tak terpakai di `ocr_ui`.
- [x] Bersihkan 5 analyzer warning lama `ocr_core`
      (`unused_import`, `unnecessary_cast`).
- [x] Update dokumen stale: status cloud API, tanggal/status AUDIT,
      README web host.

## Fase 1 — Keamanan & config ✅ (18 Nov 2026)

- [x] Bridge menyisipkan `?hostOrigin=<origin parent>` ke URL iframe
      (`web-sdk-bridge/src/OcrScannerBridge.ts`).
- [x] Web host memvalidasi `event.origin` sebelum memproses pesan dan
      membalas ke origin parent saja (`apps/web_host/lib/main.dart`).
      Fallback dev: lock origin pesan pertama + warning. Origin opaque ditolak.
- [x] ort self-host relatif (`ort/`), tanpa `localhost:9090`:
      `apps/web_host/tool/fetch_ort.mjs` (5 file runtime, ~33MB, gitignored).
- [x] `allow="camera; fullscreen"` + `allowFullscreen` pada iframe.
- [x] Dokumentasi: README bridge (bagian keamanan + troubleshooting),
      README web host, guide React, `run.md`, changeset `minor`
      (`web-sdk-bridge/.changeset/host-origin-handshake.md`).

## Fase 2 — Hasil terstruktur ✅ (23 Nov 2026)

- [x] `OcrResult.copyWith` + serialisasi `boundingBoxes` (toJson/fromJson,
      ikut di `data.boundingBoxes`); `OcrField.copyWith` &
      `OcrBoundingBox.copyWith`.
- [x] `DocumentAnalyzer` (`lib/src/doc_parser/document_analyzer.dart`) —
      deteksi tipe dokumen via kata kunci (KTP/paspor/SIM, ambang 2 kata
      kunci) dan diekspor dari `package:ocr_core`.
- [x] Wire `KtpParser` + analyzer ke `OcrRepository.recognize` untuk hasil
      **on-device dan cloud** (`_enrich`): mengisi `documentType`, `fields`,
      dan menempelkan nama field ke `boundingBoxes` lewat `OcrField.line`.
      Fields yang sudah dikirim server tidak ditimpa.
- [x] `PaddleOcrEngine` mengisi satu `OcrBoundingBox` per baris teks
      (koordinat gambar asli, sudah di-clamp ke batas gambar).
- [x] Paritas tipe bridge: `OcrBoundingBox` + `data.boundingBoxes` di
      `OcrResultPayload`; changeset `minor`.
- [x] Test: analyzer (6), serialisasi/copyWith (5), repository enrichment
      (7), bounding box engine (assertions di test batched recognition).
- [x] Keputusan tetap: parsing **client-side saja** — server cloud tetap
      mengembalikan `GENERIC` tanpa fields.

## Fase 3 — Resilience & cloud ✅ (23 Nov 2026)

- [x] Fallback cloud saat `_onDevice.recognize` **melempar exception** (bukan
      hanya mengembalikan `OcrResult` gagal).
- [x] Retry web untuk error jaringan non-`OcrModelException`
      (`TypeError`/`Failed to fetch`/`NetworkError`/`Load failed`), dengan
      pengecualian checksum mismatch (tidak transient).
- [x] Cache dictionary in-memory per URL/path (`DictLoader`, + `clearCache()`).
- [x] Cloud API multi-key: `OCR_API_KEYS` (comma-separated) + `OCR_API_KEY`
      lama, perbandingan `timingSafeEqual`, fail-closed bila tidak ada key.
- [x] Rate-limit Map dibersihkan saat melewati ambang (tanpa leak memory per
      IP) + header `Retry-After` pada 429.
- [x] Logging per-request (request id, status, durasi, IP, id key ter-hash;
      key asli tidak pernah ditulis).
- [x] `toUnifiedResponse` dipindah ke `src/unified-response.mjs` (pure,
      tanpa dependency model) dan tetap di-re-export dari `ocr-service`.

## Fase 4 — Testing & CI ✅ (23 Nov 2026)

- [x] CI Flutter: job `flutter` menjalankan `flutter analyze`
      (`ocr_core`, `ocr_ui`, `web_host`) + `flutter test` (`ocr_core`);
      path filter mencakup `packages/**` dan `apps/**`.
- [x] CI cloud API: job `cloud-api` (`node --test`).
- [x] Unit test bridge (`web-sdk-bridge/test/bridge.test.mjs`, `node --test`):
      URL tidak valid, handshake `hostOrigin`/`OCR_INIT`, targetOrigin persis
      origin iframe, pesan origin/source lain diabaikan, result melepas
      iframe+listener, timeout, close, double-open. Import internal memakai
      ekstensi `.js` agar `dist/` bisa di-resolve Node tanpa bundler.
- [x] Unit test cloud API (`services/ocr-cloud-api/test/cloud-api.test.mjs`):
      kontrak unified (sukses/low-confidence/failure) dan auth multi-key.
- [x] Unit test repository (`test/ocr_repository_test.dart`): enrichment
      on-device & cloud, fallback confidence rendah, engine throw, hasil gagal.

## Fase 5 — Mobile ⏸️ (ditunda)

Belum ada perangkat iOS/Android untuk verifikasi. Kode `flutter_onnxruntime`
masih belum terverifikasi perangkat — lihat `docs/guides/MOBILE.md`.

## Fase 6 — Docs ✅ (23 Nov 2026)

- [x] `AUDIT.md` disegarkan: tabel ringkasan, update P4/P6, verifikasi baru.
- [x] PROGRESS ini diperbarui per fase.
- [x] `services/ocr-cloud-api/.env.example`: dokumentasi `OCR_API_KEYS`
      untuk rotasi key.

---

## Verifikasi terakhir (23 Nov 2026)

| Cek | Hasil |
|---|---|
| `flutter analyze` (`ocr_core`, `ocr_ui`, `web_host`) | 0 issue |
| `flutter test` (`ocr_core`) | **49/49 lolos** |
| `npm run typecheck` + `npm test` (`web-sdk-bridge`) | lolos, **7/7** test |
| `npm test` (`services/ocr-cloud-api`) | **7/7** test |
| `npm run build` (`examples/react-demo`) | lolos |
| `flutter build web --release` (`apps/web_host`) | lolos, `build/web/ort/` ada |
| Smoke cloud API (curl multipart) | 200, `success:true`, confidence 99.2% |

### Manual di browser (thread ini)

| Cek | Hasil |
|---|---|
| Scan normal via demo (:5173 + iframe :8080) | ✅ cloud, confidence **96.9%**, `HELLO WORLD 123`, 400 ms |
| `targetOrigin` pesan host bukan `*` | ✅ browser menolak kiriman host ke embedder lain: *"target origin provided ('http://localhost:5173') does not match the recipient window's origin ('http://localhost:5174')"* |
| Buka iframe tanpa `?hostOrigin` | ✅ log `🔒 hostOrigin dikunci dari pesan pertama: http://localhost:8080` |
| Embed dari origin lain | ✅ log `⚠️ Pesan dari origin tidak dikenal diabaikan: http://localhost:5174`, embedder tidak menerima balasan apa pun |
| Hook `OCR_SCAN` `forceCloud: true` | ✅ 3/3 percobaan (`OCR_SCAN` dikirim di tick yang sama dengan `OCR_READY`, tab **hidden**): `OCR_RESULT` cloud, `HELLO WORLD 123`, 96.9%. |
| Hook `OCR_SCAN` `forceCloud: false` | ✅ 3/3 hasil on-device (100%); termasuk 2 scan back-to-back yang antre, bukan dibuang. |
| Hook `OCR_BENCH` | ✅ `OCR_BENCH_DONE` 7 kasus/1 rep, 6 ok; `synth_blank` gagal `NO_TEXT_DETECTED` (fallback cloud tanpa key → gagal, sesuai harapan). |
| Scan on-device lewat UI | ⚠️ tombol kamera/live-preview belum diklik di browser (butuh kamera/file); jalur `client.scan()` on-device sudah terbukti lewat hook `OCR_SCAN` hybrid. Cakupan unit test: bounding box & enrichment. |

### Catatan harness lokal

- `services/ocr-cloud-api/models-cache/models.json` tidak ada di checkout;
  dibuat lokal (URL `localhost:9090` + SHA256 file `.ort`) supaya init
  on-device di browser bisa jalan. Folder `models-cache/` gitignored.
- `.freebuff/static-server.js` kini menerima `PORT` dan mengirim
  `Cache-Control: no-store` — tanpa itu browser menyajikan `main.dart.js`
  lama setelah rebuild.
- Perbaikan bug: `removeEventListener('message', _handleMessage.toJS)`
  tidak pernah melepas listener (closure `.toJS` baru tiap panggilan);
  referensi listener kini disimpan dan dipakai untuk add/remove.
- **Akar masalah hook `OCR_SCAN` flaky (ditemukan):** hook lama digerakkan
  `ValueNotifier` yang hanya dibaca listener milik `_ScanHomeScreen`. Kalau
  tab/iframe sedang hidden, browser menahan `requestAnimationFrame`
  (`rafPerSec: 0`) sehingga Flutter tidak mem-build frame sama sekali; widget
  itu belum ter-mount, perintah `OCR_SCAN` masuk ke notifier tanpa listener
  dan hilang tanpa jejak. Perbaikannya: `OCR_SCAN`/`OCR_BENCH` dijalankan
  langsung dari `_OcrWebHostAppState` (tanpa butuh frame), dipisah dari UI,
  dengan antrean saat scan lain berjalan, dan `OCR_HOST_READY` dikirim dari
  `initState` (bukan `postFrameCallback`) supaya handshake tidak menggantung
  di tab hidden.

---

## Berikutnya

- Fase 5 — mobile: `examples/flutter_app`, izin kamera, verifikasi API
  `flutter_onnxruntime` di perangkat, checklist `docs/guides/MOBILE.md`.
- Cloud API: limiter Redis-based + kuota per-klien (P4 sisa).
- Detektor: rotated box + unclip ala PaddleOCR untuk dokumen miring (P3).
