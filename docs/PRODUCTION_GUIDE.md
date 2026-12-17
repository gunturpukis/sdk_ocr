# Panduan Lengkap Production & Build — SDK OCR

Dokumen ini adalah panduan end-to-end untuk men-deploy SDK OCR (`sdk_ocr`) ke **production** (dan lingkungan dev/staging), mencakup:

- arsitektur & komponen,
- persiapan infrastruktur,
- build/deploy **Flutter Web Host** (iframe scanner),
- integrasi **React / Next.js / Vue (Web)**,
- integrasi **Mobile Flutter (Android/iOS)**,
- deploy **Cloud OCR API** + proxy auth,
- format **output JSON** + **KTP / NPWP parser** + flag pembeda,
- checklist keamanan, testing, dan troubleshooting.

> Status penting (lihat `docs/AUDIT.md`): jalur web sudah tervalidasi end-to-end. Jalur mobile secara arsitektur siap, tapi **belum diverifikasi di perangkat asli** (ada langkah verifikasi API `flutter_onnxruntime` di panduan mobile).

---

## 1) Arsitektur (cara kerja)

Monorepo ini menghasilkan 1 sistem OCR hybrid (on-device dulu, fallback cloud):

| Komponen | Path | Fungsi |
|---|---|---|
| `ocr_core` | `packages/ocr_core` | Engine OCR (PaddleOCR ONNX), model manager (download+SHA256+cache), normalisasi input, policy hybrid, parser dokumen (KTP & NPWP). |
| `ocr_ui` | `packages/ocr_ui` | UI scanner Flutter siap pakai (kamera, overlay, badge). |
| Web Host (Flutter Web) | `apps/web_host` | Aplikasi scanner full-screen yang di-embed sebagai `<iframe>`. Menerima config via `postMessage`, balas hasil scan. |
| Web SDK (npm) | `web-sdk-bridge` | `@gunturpukis/ocr-scanner-react`: `OcrScannerBridge` (framework-agnostic) + hook React `useOcrScanner`. |
| Cloud OCR API | `services/ocr-cloud-api` | Node/Express + PaddleOCR server-side (`/v1/ocr/read`), auth Bearer, rate limit, CORS. |
| Demo React | `examples/react-demo` | Contoh integrasi web. |

### Alur Web (React/Next/Vue)
```text
Aplikasi Web Anda
  └─ useOcrScanner() / OcrScannerBridge
       └─ buka iframe (apps/web_host, HTTPS)
            ├─ on-device: PaddleOCR via onnxruntime-web (WASM) + model dari CDN
            └─ fallback cloud: POST {proxyBaseUrl}/v1/ocr/read (multipart image)
                                  └─ Backend proxy Anda menyuntik Authorization
                                        └─ services/ocr-cloud-api
```

### Alur Mobile (Flutter)
```text
Aplikasi Flutter
  └─ OcrScanScreen (ocr_ui) / OcrClient (ocr_core)
       ├─ on-device: flutter_onnxruntime + model .ort (download sekali, cache, SHA256)
       └─ fallback cloud: POST {baseUrl}/v1/ocr/read (Bearer)
```

### Mode hybrid / cloud-only
- `forceCloud: false` (default): **on-device dulu**. Jika confidence < threshold / init on-device gagal → fallback cloud.
- `forceCloud: true`: semua scan lewat cloud (butuh API key/proxy valid).

---

## 2) Prasyarat

### Tooling
- **Flutter SDK** (stable) + Dart (untuk `ocr_core`, `ocr_ui`, `apps/web_host`).
- **Node.js + npm** (untuk `web-sdk-bridge`, `services/ocr-cloud-api`, demo React).
- Browser modern (WebAssembly) untuk jalur web on-device.

### Infrastruktur (production)
1. **CDN/hosting model**: `models.json` + file model (`.ort`) + `dict.txt` (HTTPS).
2. **Hosting Flutter web host** (`apps/web_host/build/web`) di **HTTPS**.
3. **Cloud OCR API** (`services/ocr-cloud-api`) di server (Node.js).
4. **Backend proxy auth** (wajib untuk web production) untuk menyuntik `Authorization` ke cloud API.
5. (Opsional) Domain terpisah untuk scanner host, mis. `https://scan.yourapp.com`.

---

## 3) Konfigurasi environment (ringkas)

### Cloud OCR API (`services/ocr-cloud-api/.env`)
Salin dari `.env.example`:

```bash
PORT=3000

# Whitelist origin IFRAME web host (BUKAN origin app React/Next/Vue)
# kosong = hanya localhost yang diizinkan (dev)
CORS_ALLOWED_ORIGINS=https://scan.yourapp.com

# Auth (Bearer). Gunakan key kuat / random.
OCR_API_KEY=...rahasia...
# OCR_API_KEYS=key-baru,key-lama   # untuk rotasi tanpa downtime

# Sumber model server-side (tier medium). Gunakan CDN/S3 milik Anda, bukan URL sementara.
MODEL_DET_URL=https://cdn.yourapp.com/models/det.ort
MODEL_REC_URL=https://cdn.yourapp.com/models/rec.ort
MODEL_DICT_URL=https://cdn.yourapp.com/models/dict.txt

# Threshold sukses response cloud (0-100)
MIN_CONFIDENCE=50
```

> Catatan keamanan: jangan commit `.env`. Putar/rotasi key jika pernah terekspos.

### React demo (`examples/react-demo/.env.local`) — DEV saja
```bash
VITE_OCR_API_KEY=<key dev lokal>
```
Jangan pakai pola ini di production web (key akan terlihat di browser).

---

## 4) Model hosting (`models.json` + SHA256)

SDK on-device mengunduh model runtime (bukan dibundel), lalu verifikasi SHA256 dan cache.

- Contoh nyata: `services/ocr-cloud-api/models-cache/models.json`.
- Format manifest didefinisikan di `packages/ocr_core/lib/src/models/model_manifest.dart`.

Contoh bentuk `models.json`:
```json
{
  "version": "2026-01-01",
  "models": {
    "det": { "url": "https://cdn.yourapp.com/models/det.ort", "sha256": "<sha256>", "sizeBytes": 123456 },
    "rec": { "url": "https://cdn.yourapp.com/models/rec.ort", "sha256": "<sha256>", "sizeBytes": 123456 },
    "dict": { "url": "https://cdn.yourapp.com/models/dict.txt", "sha256": "<sha256>", "sizeBytes": 12345 }
  }
}
```

Praktik production:
- Serve lewat HTTPS + cache header wajar (file model immutable by version).
- Ganti `version` saat model berubah (memicu cache miss yang terkontrol).
- Pastikan SHA256 sesuai file aktual (SDK akan menolak mismatch).

---

## 5) Build & Deploy — Cloud OCR API

### Jalankan lokal
```bash
cd services/ocr-cloud-api
npm install
cp .env.example .env   # lalu isi
npm start
```
Tunggu log model siap, lalu cek:
```bash
curl http://localhost:3000/health
# {"status":"ok"}
```

### Endpoint
`POST /v1/ocr/read` (multipart/form-data, field `image`), header `Authorization: Bearer <key>`.

Contoh:
```bash
curl -X POST http://localhost:3000/v1/ocr/read \
  -H "Authorization: Bearer $OCR_API_KEY" \
  -F "image=@/path/ktp.jpg"
```

### Response (kontrak unified)
```json
{
  "success": true,
  "message": "OCR success",
  "meta": { "source": "cloud", "engine": "paddle_ocr_medium", "processingTimeMs": 1234 },
  "data": { "documentType": "GENERIC", "confidence": 94.2, "rawText": "...", "fields": null },
  "error": null
}
```
> Catatan: server mengembalikan `documentType/fields` generik; **enrichment dokumen (tipe + fields JSON KTP/NPWP) dilakukan di client `ocr_core`** (dipakai web host / mobile).

### Deploy production (panduan)
- Jalankan sebagai service Node.js (PM2/systemd/container) di belakang reverse proxy HTTPS.
- Set env (`OCR_API_KEY`, `CORS_ALLOWED_ORIGINS`, `MODEL_*_URL`, `MIN_CONFIDENCE`).
- Batasi ukuran upload (sudah 10MB di server) dan tambahkan limit di reverse proxy.
- Rate limit saat ini in-memory (cukup MVP). Untuk skala production, gunakan rate limit terpusat (mis. Redis/gateway).
- Simpan log request (tanpa body gambar/key) — server sudah log metadata dasar.

### CORS (penting)
Request browser ke cloud API berasal dari **origin iframe web host** (domain `apps/web_host`), **bukan** origin React/Next/Vue. Karena itu whitelist **origin web host** di `CORS_ALLOWED_ORIGINS`.
- Dev: `localhost/127.0.0.1` otomatis diizinkan (selain `NODE_ENV=production`).
- Production dengan proxy same-origin: CORS pada dasarnya tidak jadi isu browser-side.

---

## 6) Build & Deploy — Flutter Web Host (`apps/web_host`)

Web host inilah yang dibuka sebagai iframe oleh Web SDK.

### 1. Siapkan asset onnxruntime-web (sekali per environment build)
`web/index.html` memuat ORT dari path relatif `web/ort/` (sub-path safe). Isi folder (gitignored) sebelum build:
```bash
cd apps/web_host
node tool/fetch_ort.mjs
```

### 2. Build release
```bash
cd apps/web_host
flutter pub get
flutter build web --release
```
Output: `apps/web_host/build/web/`.

### 3. Hosting
- Host `build/web/` di **HTTPS** (contoh `https://scan.yourapp.com`).
- Pastikan bisa di-embed iframe oleh domain aplikasi Anda:
  - jangan kirim `X-Frame-Options: DENY`;
  - jika pakai CSP, izinkan `frame-ancestors` untuk domain app Anda.
- Karena asset ORT di-load relatif (`ort/`), hosting di sub-path aman.

### 4. Kontrak postMessage (ringkas)
- Host membaca `?hostOrigin=<origin parent>` (disisipkan otomatis oleh `OcrScannerBridge`).
- Pesan masuk divalidasi origin; balasan dikirim ke origin yang tervalidasi (bukan `*`).
- Handshake: `OCR_HOST_READY` → `OCR_INIT` → `OCR_READY` → (`OCR_RESULT` / `OCR_ERROR`).

### Catatan keamanan iframe
- Selalu embed lewat `OcrScannerBridge` (agar `hostOrigin` terisi benar).
- `apiKey` di `OCR_INIT` hanya untuk dev/testing lokal; production gunakan proxy.

---

## 7) Build & Publish — Web SDK (`web-sdk-bridge`)

Package: `@gunturpukis/ocr-scanner-react` (ESM, React peer dep >=18). Berisi:
- `OcrScannerBridge` (framework-agnostic, bisa dipakai Vue/vanilla)
- `useOcrScanner` (hook React)

### Build lokal
```bash
cd web-sdk-bridge
npm install
npm run build
# opsional: npm run typecheck
```

### Konsumsi lokal (monorepo / sebelum publish)
```bash
# dari consumer
npm i /path/to/sdk_ocr/web-sdk-bridge
# atau npm pack lalu install tarball
```

### Publish npm (manual)
```bash
cd web-sdk-bridge
npm login
npm run typecheck && npm run build
npm publish --dry-run
npm publish   # scoped package sudah publishConfig.access=public
```

### Rilis via Changesets (sesuai repo)
```bash
cd web-sdk-bridge
npx changeset           # catat perubahan
npx changeset version   # bump version + CHANGELOG
git tag v$(node -p "require('./package.json').version")
git push --tags         # trigger workflow release (provenance) sesuai repo
```

---

## 8) Integrasi Web — React (Vite/CRA)

### Install
```bash
npm i @gunturpukis/ocr-scanner-react
```

### Pakai hook
```tsx
import { useOcrScanner } from "@gunturpukis/ocr-scanner-react";

export function ScanButton() {
  const { status, progress, result, error, readiness, open } = useOcrScanner({
    iframeUrl: import.meta.env.VITE_OCR_IFRAME_URL,      // https://scan.yourapp.com
    proxyBaseUrl: import.meta.env.VITE_OCR_PROXY_URL,    // /ocr-proxy (same-origin)
    modelManifestUrl: import.meta.env.VITE_OCR_MANIFEST_URL,
    confidenceThreshold: 85,
    forceCloud: false,
  });

  return (
    <>
      <button onClick={() => open().catch(() => {})} disabled={status === "scanning"}>
        {status === "scanning" ? `Memindai… ${Math.round(progress * 100)}%` : "Scan Dokumen"}
      </button>
      {readiness && <small>engine: {readiness}</small>}
      {error && <p>{error}</p>}
      {result?.success && <pre>{JSON.stringify(result.data.fields, null, 2)}</pre>}
    </>
  );
}
```

### Production build (Vite)
```bash
npm run build
npm run preview   # uji lokal hasil build
```
Pastikan env `VITE_*` menunjuk ke URL production (HTTPS).

### Catatan penting
- `open()` me-reject saat gagal/dibatalkan → selalu `.catch()` / tangani `error`.
- Config hook di-capture sekali per mount: render komponen scanner setelah config async siap.
- `apiKey` hanya untuk dev lokal. Production: proxy same-origin.

---

## 9) Integrasi Web — Next.js (App Router)

### Komponen client (wajib)
```tsx
// components/ScanButton.tsx
"use client";
import { useOcrScanner } from "@gunturpukis/ocr-scanner-react";

export default function ScanButton() {
  const { status, progress, result, error, open } = useOcrScanner({
    iframeUrl: process.env.NEXT_PUBLIC_OCR_IFRAME_URL!,
    proxyBaseUrl: "/api/ocr", // proxy same-origin
    modelManifestUrl: process.env.NEXT_PUBLIC_OCR_MANIFEST_URL!,
    confidenceThreshold: 85,
    forceCloud: false,
  });

  return (
    <button onClick={() => open().catch(() => {})} disabled={status === "scanning"}>
      {status === "scanning" ? `Memindai… ${Math.round(progress * 100)}%` : "Scan Dokumen"}
    </button>
  );
}
```

### Lazy-load (hindari SSR)
```tsx
import dynamic from "next/dynamic";
const ScanButton = dynamic(() => import("@/components/ScanButton"), { ssr: false });
```

### Proxy Route Handler (production, kunci API di server)
```ts
// app/api/ocr/[...path]/route.ts
export const runtime = "nodejs";

const UPSTREAM = process.env.OCR_API_URL!; // jangan NEXT_PUBLIC_*
const API_KEY = process.env.OCR_API_KEY!;   // jangan NEXT_PUBLIC_*

export async function POST(req: Request, { params }: { params: Promise<{ path: string[] }> }) {
  const { path } = await params;
  const form = await req.formData();
  const upstream = await fetch(`${UPSTREAM}/${path.join("/")}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${API_KEY}` },
    body: form,
  });
  return new Response(upstream.body, {
    status: upstream.status,
    headers: { "content-type": upstream.headers.get("content-type") ?? "application/json" },
  });
}
```

### Env
```bash
NEXT_PUBLIC_OCR_IFRAME_URL=https://scan.yourapp.com
NEXT_PUBLIC_OCR_MANIFEST_URL=https://cdn.yourapp.com/models/models.json
OCR_API_URL=https://ocr-api.internal
OCR_API_KEY=...rahasia...
```

### Build
```bash
npm run build
npm run start
```

---

## 10) Integrasi Web — Vue 3 / Nuxt 3

Gunakan `OcrScannerBridge` langsung (framework-agnostic).

```ts
import { OcrScannerBridge } from "@gunturpukis/ocr-scanner-react";

const bridge = new OcrScannerBridge({
  iframeUrl: import.meta.env.VITE_OCR_IFRAME_URL,
  proxyBaseUrl: "/api/ocr",
  modelManifestUrl: import.meta.env.VITE_OCR_MANIFEST_URL,
  forceCloud: false,
  onProgress: (p) => console.log(p),
  onReady: (r) => console.log("ready", r),
});

const result = await bridge.open(); // tampilkan result.data.fields / rawText
// bridge.close() saat unmount
```

Nuxt 3:
- bungkus pemanggilan di `<ClientOnly>` / jalankan di client,
- buat proxy server route untuk menyuntik `Authorization` (jangan expose key),
- pakai env publik untuk URL iframe/manifest, env privat untuk API key/upstream.

---

## 11) Integrasi Mobile — Flutter (Android/iOS)

### Dependency
```yaml
dependencies:
  ocr_core:
    path: ../sdk_ocr/packages/ocr_core   # atau git/private package
  ocr_ui:
    path: ../sdk_ocr/packages/ocr_ui     # opsional
  camera: ^0.12.0+2
```

### Izin
- iOS `Info.plist`: `NSCameraUsageDescription` (+ photo library jika perlu).
- Android `AndroidManifest.xml`: `android.permission.CAMERA` (minSdk 21+).

### Verifikasi API onnxruntime (WAJIB sebelum release mobile)
Cocokkan nama API `flutter_onnxruntime` yang terpasang dengan implementasi:
```bash
grep -rn "createSession\|asFlattenedList\|OrtValue.fromList" \
  ~/.pub-cache/hosted/pub.dev/flutter_onnxruntime-*/lib/
```
Sesuaikan `packages/ocr_core/lib/src/engine/inference_session_mobile.dart` bila perlu.

### Inisialisasi + scan
```dart
final client = OcrClient(
  apiKey: const String.fromEnvironment('OCR_API_KEY'), // dev; production pakai proxy/backend
  baseUrl: 'https://ocr-api.yourapp.com',
  modelManifestUrl: 'https://cdn.yourapp.com/models/models.json',
  confidenceThreshold: 85,
);

final readiness = await client.prepare(
  onProgress: (p) => print('model ${(p * 100).toStringAsFixed(0)}%'),
);

final result = await client.scan(imageBytes); // hybrid
if (result.success) {
  print(result.rawText);
  print(result.toJson()); // JSON lengkap
}
```

### UI siap pakai
```dart
OcrScanScreen(
  client: client,
  onResult: (result) {
    if (result.success) Navigator.pop(context, result);
  },
);
```

### Build release
```bash
flutter build apk --release
flutter build appbundle --release
flutter build ios --release
```
Pastikan manifest model/CDN dapat diakses dari device, dan endpoint cloud pakai HTTPS.

---

## 12) Format Output JSON & Parser Dokumen (KTP / NPWP)

### JSON hasil scan (`OcrResult.toJson()`)
Struktur utama:
```json
{
  "success": true,
  "data": {
    "confidence": 96.4,
    "rawText": "NIK ...\nNAMA ...",
    "documentType": "ID_CARD",
    "fields": {
      "nik": "3174...",
      "name": "BUDI SANTOSO"
    },
    "boundingBoxes": [ { "field": "nik", "x": 0, "y": 0, "width": 0, "height": 0 } ]
  },
  "meta": { "source": "onDevice", "processingTimeMs": 842 },
  "error": null
}
```

### Field KTP yang diekstrak (`KtpParser`)
`nik`, `name`, `birthPlaceDate`, `gender`, `bloodType`, `address`, `rtRw`, `village`, `district`, `religion`, `maritalStatus`, `occupation`, `nationality`, `validUntil`.

`data.fields` berisi **nilai flat** (`key -> string`), bukan objek `{value, confidence, line}`.
Confidence global dibaca dari `data.confidence`.

### Field NPWP yang diekstrak (`NpwpParser`)
`npwp`, `name`, `address`, `kpp`, `nik`, `registeredDate`. Mendukung NPWP lama 15 digit
(`xx.xxx.xxx.x-xxx.xxx`) dan NPWP baru berupa NIK 16 digit. Untuk format kartu tanpa label
`NAMA`/`ALAMAT`, parser mencoba heuristik baris (nama → alamat) dari teks OCR.

### Flag pembeda parser
Gunakan `documentType` saat memanggil `scan()` / config web:

| Flag | Efek |
|---|---|
| `AUTO` / tidak diisi | Deteksi otomatis KTP vs NPWP dari teks OCR (default) |
| `KTP` / `ID_CARD` | Paksa parser KTP (`OcrDocumentType.idCard`) |
| `NPWP` | Paksa parser NPWP (`OcrDocumentType.npwp`) |

Contoh Dart:
```dart
final ktp = await client.scan(bytes, documentType: OcrDocumentType.idCard);
final npwp = await client.scan(bytes, documentType: OcrDocumentType.npwp);
final auto = await client.scan(bytes); // deteksi otomatis
```

Contoh Web (React):
```ts
useOcrScanner({ ...config, documentType: 'NPWP' }); // 'AUTO' | 'KTP' | 'NPWP'
```

### Pakai parser langsung (Dart)
```dart
import 'package:ocr_core/ocr_core.dart';

const rawText = '...hasil OCR...';
final analysis = DocumentAnalyzer.analyze(rawText);    // tipe dokumen
final ktpFields = KtpParser.parse(rawText);             // KtpFields
final ktpJson = KtpParser.parseToJson(rawText);         // Map<String, String>
final npwpFields = NpwpParser.parse(rawText);            // NpwpFields
final npwpJson = NpwpParser.parseToJson(rawText);        // Map<String, String>
final fullJson = (await client.scan(bytes)).toJson();   // hasil scan lengkap
```

### Perilaku penting
- Deteksi dokumen berbasis keyword (client-side). `NIK` saja tidak cukup; butuh minimal beberapa keyword KTP. Kata `NPWP` diprioritaskan karena kartu NPWP baru juga memuat `NIK`.
- Jika OCR salah baca label/nilai (mis. `Tg1`), parser sudah ditoleransi untuk beberapa kasus umum; tambahkan normalisasi + test saat menemukan pola baru.
- `OcrResult.fromJson()` tetap kompatibel membaca format lama (`fields` berisi `{value, confidence, line}`).
- Untuk dokumen tak dikenal, `data.fields` bisa `null` dan `documentType` bisa `GENERIC`.

---

## 13) Keamanan Production Checklist

- [ ] **Jangan expose API key ke browser**. Gunakan proxy backend (same-origin) yang menyuntik `Authorization`.
- [ ] `OCR_API_KEY` kuat/random; simpan di secret manager/env server (bukan repo).
- [ ] `CORS_ALLOWED_ORIGINS` di cloud API di-set ke origin **web host iframe** yang tepat.
- [ ] Web host & model & API di **HTTPS** (hindari mixed content; iframe kamera butuh secure context).
- [ ] CSP/`X-Frame-Options` mengizinkan embedding web host hanya dari origin yang dipercaya.
- [ ] Jangan log isi gambar/PII mentah OCR secara berlebihan; redaksi bila perlu.
- [ ] Rate limit di gateway/redis untuk production skala besar.
- [ ] Rotasi key (`OCR_API_KEYS`) bila ada indikasi kebocoran.
- [ ] Validasi ukuran/tipe upload di proxy dan API.

---

## 14) Checklist Build & Smoke Test

### Web
- [ ] `node apps/web_host/tool/fetch_ort.mjs` dijalankan sebelum build web host.
- [ ] `flutter build web --release` sukses.
- [ ] Web host bisa dibuka langsung (HTTPS) dan asset `ort/` termuat.
- [ ] `npm run build` web-sdk-bridge / app React sukses.
- [ ] Scan pertama men-download model (progress naik) lalu `OCR_READY`.
- [ ] Hasil scan menampilkan `rawText` dan `data.fields` (JSON KTP/NPWP, flat).
- [ ] Fallback cloud berfungsi (paksa threshold tinggi / forceCloud).
- [ ] Proxy menyuntik auth; key tidak muncul di DevTools Network.

### API
- [ ] `GET /health` = 200.
- [ ] `POST /v1/ocr/read` dengan key valid = hasil OCR.
- [ ] Key salah = 401.
- [ ] Rate limit = 429.

### Mobile
- [ ] `flutter analyze` / `flutter test` paket terkait lulus.
- [ ] Verifikasi API `flutter_onnxruntime` selesai.
- [ ] Scan di device fisik (online/offline dengan model cache) lulus.
- [ ] `flutter build apk/appbundle/ios --release` sukses.

---

## 15) Troubleshooting cepat

| Gejala | Penyebab umum | Solusi |
|---|---|---|
| `INVALID_API_KEY` / 401 | Proxy tidak menyuntik auth / key salah | Cek proxy server, env `OCR_API_KEY`, header `Authorization` |
| Scanner timeout | `iframeUrl` salah/tidak bisa dibuka/HTTPS issue | Buka iframeUrl langsung di browser, cek console/CSP/mixed-content |
| Iframe blank / mixed content | Halaman HTTPS meng-iframe HTTP | Host web host di HTTPS |
| `blocked by CORS policy` | Whitelist origin salah | Set `CORS_ALLOWED_ORIGINS` ke origin **iframe web host** (atau pakai proxy same-origin) |
| `ort.min.js` 404 / selalu cloud | `web/ort/` belum diisi | Jalankan `node apps/web_host/tool/fetch_ort.mjs`, rebuild web host |
| Kamera tidak muncul | Izin ditolak / bukan secure context | Izinkan kamera, gunakan HTTPS/localhost |
| Model download lambat pertama kali | Model besar (~100MB+) | Normal; tampilkan progress, pastikan CDN cepat & cache |
| `birthPlaceDate`/field KTP kosong | OCR misread label/nilai | Cek `rawText`; tambah normalisasi regex di `KtpParser` + test |
| Mobile crash init on-device | API `flutter_onnxruntime` mismatch | Verifikasi & sesuaikan `inference_session_mobile.dart` |

---

## 16) Referensi file penting

- Root README: `README.md`
- Audit/status: `docs/AUDIT.md`, `docs/PROGRESS.md`
- Guide per platform: `docs/guides/REACT.md`, `docs/guides/NEXTJS.md`, `docs/guides/VUE.md`, `docs/guides/MOBILE.md`
- Web bridge: `web-sdk-bridge/README.md`, `web-sdk-bridge/src/OcrScannerBridge.ts`
- Web host: `apps/web_host/README.md`, `apps/web_host/lib/main.dart`
- Cloud API: `services/ocr-cloud-api/README.md`, `services/ocr-cloud-api/.env.example`
- Parser KTP: `packages/ocr_core/lib/src/doc_parser/document_parser.dart`
- Kontrak hasil: `packages/ocr_core/lib/src/models/ocr_result.dart`
- Contoh demo: `examples/react-demo/src/App.tsx`
