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

## Verifikasi terakhir

| Cek | Hasil |
|---|---|
| `flutter test` (`packages/ocr_core`) | 31/31 lolos |
| `flutter analyze` (`ocr_core`, `ocr_ui`, `web_host`) | 0 issue |
| `npm ci && npm run typecheck` (`web-sdk-bridge`) | lolos |
| `npm pack --dry-run` (`web-sdk-bridge`) | lolos |
| `npm run build` (`examples/react-demo`) | lolos |
| `flutter build web --release` (`apps/web_host`) | lolos, `build/web/ort/` ada |

### Manual (belum dijalankan di browser thread ini)

- [ ] Scan normal via demo (localhost:5173 + iframe :8080).
- [ ] `targetOrigin` pesan host = `http://localhost:5173` (bukan `*`).
- [ ] Buka iframe tanpa `?hostOrigin` → lock origin + warning.
- [ ] Embed dari origin lain → pesan ditolak.

---

## Berikutnya

### Fase 2 — Sambungkan fitur terstruktur (belum)
- `copyWith` + serialisasi `boundingBoxes` di `OcrResult`.
- `DocumentAnalyzer` (deteksi tipe via keyword) + wire `KtpParser` ke
  `OcrRepository.recognize` untuk hasil on-device & cloud.
- Isi `OcrBoundingBox` dari `DetectedBox` di `PaddleOcrEngine`.
- Test analyzer + serialisasi.
- Keputusan: parsing **client-side saja** (server tetap `GENERIC`).

### Fase 3 — Resilience & cloud (belum)
- Fallback cloud saat `_onDevice.recognize` melempar exception.
- Retry web untuk error fetch (bukan cuma `OcrModelException`).
- Cache dictionary, rate-limit eviction, multi-key, logging.

### Fase 4 — Testing & CI (belum)
- Job CI Flutter (`analyze` + `test`), path filter `packages/**`, `apps/**`.
- Unit test bridge (origin/timeout), cloud API, `OcrRepository`.

### Fase 5 — Mobile (ditunda, belum ada device)
- `examples/flutter_app`, izin kamera, verifikasi API `flutter_onnxruntime`,
  checklist `docs/guides/MOBILE.md`.

### Fase 6 — Docs (sebagian)
- Refresh AUDIT penuh setelah Fase 2–4.
