# Panduan Consume SDK OCR (Web & Mobile)

Panduan ini menjelaskan cara **menggunakan (consume)** SDK OCR pada aplikasi Anda, untuk:
- **Web** (React / Next.js / Vue / vanilla JS) lewat `@gunturpukis/ocr-scanner-react` + `apps/web_host` (iframe scanner).
- **Mobile/App** (Flutter) lewat `ocr_core` (+ `ocr_ui` opsional).

Dokumen ini fokus ke langkah integrasi (step-by-step). Untuk detail deploy/infra production, lihat juga [`docs/PRODUCTION_GUIDE.md`](./PRODUCTION_GUIDE.md).

---

## 1. Pilih mode integrasi

| Kebutuhan | Gunakan |
|---|---|
| Aplikasi web (React/Next/Vue) | Web SDK (`web-sdk-bridge`) + Flutter Web Host (`apps/web_host`) |
| Aplikasi Flutter (Android/iOS) | Paket Dart `ocr_core` (dan `ocr_ui` untuk UI siap pakai) |
| Hanya butuh API OCR mentah (tanpa parsing KTP/NPWP) | Cloud API `POST /v1/ocr/read` (tidak direkomendasikan untuk kebutuhan field KTP/NPWP) |

> **Penting:** Parsing/enrichment dokumen (deteksi `ID_CARD`/`NPWP` + `data.fields`) dilakukan di **client `ocr_core`** (dipakai web host / app Flutter). Cloud API (`/v1/ocr/read`) mengembalikan hasil OCR generik (`documentType: "GENERIC"`, `fields: null`). Jadi untuk mendapat field KTP/NPWP, consume lewat SDK/web host/app — bukan langsung ke endpoint cloud mentah.

---

## 2. Konsep penting (berlaku untuk Web & Mobile)

### 2.1 Mode scan
- `forceCloud: false` (default/hybrid): coba **on-device** dulu, lalu fallback ke cloud jika confidence di bawah threshold / on-device gagal.
- `forceCloud: true`: semua scan lewat **cloud** (butuh endpoint cloud/proxy + API key valid).

### 2.2 Flag parser dokumen (`documentType`)
Flag ini menentukan parser mana yang dipakai:

| Flag | Makna |
|---|---|
| `AUTO` / `null` / tidak diisi | Deteksi otomatis dari teks OCR (default) |
| `KTP` / `ID_CARD` | Paksa parser KTP |
| `NPWP` | Paksa parser NPWP |

### 2.3 Bentuk output (kontrak JSON)
Hasil sukses (`OcrResult.toJson()` / payload `OCR_RESULT`):

```json
{
  "success": true,
  "data": {
    "confidence": 97.12,
    "rawText": "...",
    "documentType": "NPWP",
    "fields": {
      "npwp": "09.254.294.3-407.000",
      "name": "KOJIB",
      "address": "JL.GATOT SUBROTO KAV.40-42 ...",
      "registeredDate": "10-12-2000"
    },
    "boundingBoxes": []
  },
  "meta": {
    "source": "cloud",
    "processingTimeMs": 1778
  }
}
```

Catatan:
- `data.confidence` = confidence **global** (0-100).
- `data.fields` = **flat** (`key -> string`). Bukan lagi `{value, confidence, line}` per field.
- `data.fields` bisa `null`/tidak ada jika tidak terdeteksi.
- `data.documentType` bisa `ID_CARD`, `NPWP`, atau `GENERIC`.

### 2.4 Field parser

**KTP (`ID_CARD`)**: `nik`, `name`, `birthPlaceDate`, `gender`, `bloodType`, `address`, `rtRw`, `village`, `district`, `religion`, `maritalStatus`, `occupation`, `nationality`, `validUntil`.

**NPWP**: `npwp`, `name`, `address`, `kpp`, `nik`, `registeredDate`.
- Mendukung NPWP lama (15 digit, format `xx.xxx.xxx.x-xxx.xxx`) dan NPWP baru (NIK 16 digit).
- Untuk format kartu tanpa label `NAMA`/`ALAMAT`, parser memakai heuristik baris dari teks OCR.

> Catatan nama field: key memakai camelCase Inggris (mis. `registeredDate`, `birthPlaceDate`) agar konsisten dengan field KTP yang sudah ada.

---

## 3. Integrasi Web (React / Next.js / Vue / Vanilla JS)

### Arsitektur web
```text
Aplikasi Web Anda
  -> OcrScannerBridge / useOcrScanner (@gunturpukis/ocr-scanner-react)
     -> iframe (apps/web_host / Flutter Web)
        -> on-device OCR (onnxruntime-web WASM + model dari CDN) ATAU
        -> cloud OCR (POST {proxyBaseUrl}/v1/ocr/read)
           -> backend proxy Anda (inject Authorization)
              -> ocr-cloud-api
```

### Step W1 — Siapkan Cloud OCR API
1. Masuk ke `services/ocr-cloud-api`.
2. Salin env: `cp .env.example .env`
3. Isi minimal:
   ```bash
   PORT=3000
   CORS_ALLOWED_ORIGINS=http://localhost:8080   # origin IFRAME web host (bukan origin app web)
   OCR_API_KEY=dev-secret-key-change-me
   MODEL_DET_URL=https://.../det.onnx
   MODEL_REC_URL=https://.../rec.onnx
   MODEL_DICT_URL=https://.../ppocr_keys_v1.txt
   MIN_CONFIDENCE=50
   ```
4. Jalankan:
   ```bash
   npm install
   npm start
   ```
5. Verifikasi:
   ```bash
   curl http://localhost:3000/health
   ```

Catatan CORS: `CORS_ALLOWED_ORIGINS` harus berisi **origin web host iframe** (tempat `apps/web_host` di-host), bukan origin aplikasi React/Vue Anda.

### Step W2 — Siapkan model manifest + file model (untuk mode on-device/hybrid)
Siapkan `models.json` + file model (`.ort`) + `dict.txt` di CDN/hosting HTTPS yang bisa diakses browser.

Contoh bentuk `models.json` (lihat `packages/ocr_core/lib/src/models/model_manifest.dart`):
```json
{
  "version": "1.0.0",
  "models": {
    "det": { "url": "https://cdn.example.com/models/det.ort", "sha256": "...", "sizeBytes": 123 },
    "rec": { "url": "https://cdn.example.com/models/rec.ort", "sha256": "...", "sizeBytes": 123 },
    "dict": { "url": "https://cdn.example.com/models/dict.txt", "sha256": "...", "sizeBytes": 123 }
  }
}
```

Jika hanya pakai `forceCloud: true`, model manifest tetap wajib diisi di config saat ini (dipakai init host), tapi jalur scan cloud tidak butuh download model on-device untuk inference.

### Step W3 — Build & host Flutter Web Host (`apps/web_host`)
Web host adalah UI scanner yang di-embed sebagai iframe.

1. Pastikan asset onnxruntime web tersedia:
   ```bash
   node apps/web_host/tool/fetch_ort.mjs
   ```
2. Build:
   ```bash
   cd apps/web_host
   flutter pub get
   flutter build web --release
   ```
3. Host folder `apps/web_host/build/web` di HTTPS (contoh: `https://scan.yourapp.com/`).

Dev lokal (contoh):
```bash
cd apps/web_host
flutter run -d chrome --web-port 8080
```

Catatan:
- Web host harus di-serve sebagai aplikasi web (bukan dibuka sebagai file lokal).
- Setelah ganti kode web host, **build ulang** dan **hard refresh** browser (cache bisa menyajikan bundle lama).

### Step W4 — Siapkan backend proxy (WAJIB untuk production web)
Jangan taruh `OCR_API_KEY` di browser production. Buat endpoint proxy same-origin di backend Anda yang meneruskan request ke cloud OCR dan menyuntik header Authorization.

Contoh konsep (Express):
```js
app.post('/api/ocr/read', upload.single('image'), async (req, res) => {
  const form = new FormData();
  form.append('image', new Blob([req.file.buffer]), req.file.originalname || 'image.jpg');
  const r = await fetch(`${process.env.OCR_API_BASE_URL}/v1/ocr/read`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${process.env.OCR_API_KEY}` },
    body: form,
  });
  res.status(r.status).json(await r.json());
});
```

Lalu set `proxyBaseUrl` ke origin backend Anda (mis. `https://app.yourcompany.com`), **bukan** URL cloud OCR langsung.

### Step W5 — Install SDK web
Di aplikasi web Anda:
```bash
npm i @gunturpukis/ocr-scanner-react
```

Untuk monorepo lokal/dev, bisa pakai `file:`/workspace dependency sesuai setup Anda.

### Step W6 — Pakai di React
```tsx
import { useState } from 'react';
import { useOcrScanner } from '@gunturpukis/ocr-scanner-react';
import type { OcrDocumentTypeHint } from '@gunturpukis/ocr-scanner-react';

export function KtpScanner() {
  const [docType, setDocType] = useState<OcrDocumentTypeHint>('KTP'); // AUTO | KTP | NPWP

  const { status, progress, result, error, readiness, open, close } = useOcrScanner({
    iframeUrl: 'https://scan.yourapp.com',          // URL host apps/web_host
    proxyBaseUrl: 'https://app.yourapp.com',         // proxy Anda (production)
    modelManifestUrl: 'https://cdn.yourapp.com/models/models.json',
    confidenceThreshold: 85,
    forceCloud: false,                               // hybrid
    documentType: docType,                           // flag parser
    onLog: (msg) => console.log('[ocr]', msg),
  });

  const scan = async () => {
    try {
      const payload = await open(); // resolve saat scan selesai
      if (payload.success) {
        console.log(payload.data.confidence); // number
        console.log(payload.data.fields);     // { nik: "...", name: "..." } (flat)
      }
    } catch (e) {
      // open() reject saat gagal/ditutup/timeout
      console.error(e);
    }
  };

  return (
    <div>
      <select value={docType} onChange={(e) => setDocType(e.target.value as OcrDocumentTypeHint)}>
        <option value="AUTO">AUTO</option>
        <option value="KTP">KTP</option>
        <option value="NPWP">NPWP</option>
      </select>

      <button onClick={scan} disabled={status === 'scanning'}>
        {status === 'scanning' ? `Scanning ${Math.round(progress * 100)}%` : 'Scan'}
      </button>
      <button onClick={close}>Close</button>

      <div>Status: {status} {readiness ? `(ready: ${readiness})` : ''}</div>
      {error && <pre>{error}</pre>}
      {result?.success && <pre>{JSON.stringify(result.data.fields, null, 2)}</pre>}
    </div>
  );
}
```

**Catatan penting (React hook):**
- `open()` bisa **reject** (timeout/init gagal/user close). Selalu `try/catch` atau `.catch(...)`.
- Config hook ditangkap **sekali per mount**. Jika `documentType`/config berubah dinamis, remount komponen/hook (mis. pakai `key={documentType}`) atau buat ulang bridge.

### Step W7 — Pakai di Next.js (App Router)
Komponen yang memanggil hook harus client component.

```tsx
'use client';
import dynamic from 'next/dynamic';

const Scanner = dynamic(() => import('./KtpScanner'), { ssr: false });

export default function Page() {
  return <Scanner />;
}
```

Gunakan env publik untuk URL non-rahasia (`NEXT_PUBLIC_*`). Jangan expose API key OCR ke browser.

### Step W8 — Pakai di Vue / Vanilla JS (tanpa React)
Gunakan `OcrScannerBridge` langsung:

```ts
import { OcrScannerBridge } from '@gunturpukis/ocr-scanner-react';

const bridge = new OcrScannerBridge({
  iframeUrl: 'https://scan.yourapp.com',
  proxyBaseUrl: 'https://app.yourapp.com',
  modelManifestUrl: 'https://cdn.yourapp.com/models/models.json',
  confidenceThreshold: 85,
  forceCloud: false,
  documentType: 'NPWP', // AUTO | KTP | NPWP
  onProgress: (p) => console.log('progress', p),
  onReady: (r) => console.log('ready', r),
  onLog: (msg) => console.log('log', msg),
});

async function scan() {
  try {
    const result = await bridge.open();
    console.log(result.data.documentType, result.data.fields);
  } catch (e) {
    console.error(e);
  } finally {
    // bridge.close(); // panggil jika perlu menutup manual
  }
}
```

### Step W9 — Cara membaca hasil
```ts
const payload = await bridge.open(); // atau dari hook `result`
if (!payload.success) {
  console.error(payload.error?.code, payload.error?.detail);
  return;
}

const confidence = payload.data.confidence; // number (global)
const docType = payload.data.documentType;  // "ID_CARD" | "NPWP" | "GENERIC"
const fields = payload.data.fields ?? {};   // flat map: { nik: "..." }

// Contoh KTP
const nik = fields['nik'];

// Contoh NPWP
const npwp = fields['npwp'];
const registeredDate = fields['registeredDate'];
```

### Step W10 — Checklist Web
- [ ] `iframeUrl` menunjuk ke web host yang bisa diakses (HTTPS di production).
- [ ] `proxyBaseUrl` menunjuk ke proxy backend Anda (production) / cloud API lokal (dev).
- [ ] `CORS_ALLOWED_ORIGINS` cloud API berisi origin **iframe web host**.
- [ ] `modelManifestUrl` bisa diakses browser (CORS/HTTPS ok).
- [ ] `documentType` diset sesuai kebutuhan (`KTP`/`NPWP`/`AUTO`).
- [ ] Jangan pakai `apiKey` di browser production.
- [ ] Jika ganti web host code: build ulang + hard refresh.

---

## 4. Integrasi Mobile / App (Flutter)

### Arsitektur mobile
```text
Aplikasi Flutter
  -> OcrScanScreen (ocr_ui) / OcrClient (ocr_core)
     -> on-device OCR (flutter_onnxruntime + model .ort dari manifest) ATAU
     -> cloud OCR (POST baseUrl/v1/ocr/read, Bearer)
```

### Step M1 — Tambahkan dependency
Karena repo ini monorepo, untuk development lokal bisa pakai path dependency:

`pubspec.yaml` (aplikasi Flutter Anda):
```yaml
dependencies:
  ocr_core:
    path: ../sdk_ocr/packages/ocr_core
  ocr_ui:
    path: ../sdk_ocr/packages/ocr_ui
```

Sesuaikan path relatif. Jika paket dipublish/internal registry, gunakan versi/package source yang sesuai.

Lalu:
```bash
flutter pub get
```

### Step M2 — Siapkan Cloud API + manifest model
Sama seperti web:
- Cloud OCR API untuk fallback/cloud-only (`baseUrl`).
- `models.json` + model `.ort` + `dict.txt` untuk mode on-device/hybrid.

### Step M3 — Izin platform (camera/image)
Jika memakai `ocr_ui` (`OcrScanScreen`) / image picker/camera, pastikan izin platform sudah dikonfigurasi di app Anda.

Android (`AndroidManifest.xml`): izin kamera (dan fitur kamera) sesuai kebutuhan.
iOS (`Info.plist`): `NSCameraUsageDescription` (dan permission foto jika dipakai).

> Ikuti juga requirement plugin yang dipakai app Anda (camera/image_picker). Cek dokumentasi plugin versi yang Anda gunakan.

### Step M4 — Inisialisasi `OcrClient`
```dart
import 'dart:typed_data';
import 'package:ocr_core/ocr_core.dart';

final client = OcrClient(
  apiKey: const String.fromEnvironment('OCR_API_KEY'), // jangan hardcode production
  baseUrl: 'https://ocr-api.yourapp.com',
  modelManifestUrl: 'https://cdn.yourapp.com/models/models.json',
  confidenceThreshold: 85,
);
```

### Step M5 — Warm-up / prepare (disarankan)
Panggil saat splash/init screen agar model on-device siap:

```dart
final readiness = await client.prepare(
  onProgress: (p) {
    // p = 0.0 - 1.0 (progress download model)
    print('Download model: ${(p * 100).toStringAsFixed(0)}%');
  },
);

print(readiness); // OcrReadiness.onDeviceReady / OcrReadiness.cloudOnlyFallback
```

`prepare()` aman dipanggil berulang (idempotent). Jika init on-device gagal, SDK akan fallback ke cloud-only (selama cloud tersedia).

### Step M6 — Scan gambar (API langsung)
```dart
final Uint8List imageBytes = ...; // dari camera/file picker

// AUTO (deteksi otomatis KTP/NPWP)
final result = await client.scan(imageBytes);

// Paksa KTP
final ktp = await client.scan(imageBytes, documentType: OcrDocumentType.idCard);

// Paksa NPWP
final npwp = await client.scan(imageBytes, documentType: OcrDocumentType.npwp);

// Paksa cloud
final cloud = await client.scan(imageBytes, forceCloud: true);

if (result.success) {
  print(result.confidence);      // global confidence
  print(result.documentType);    // OcrDocumentType.idCard / npwp / generic
  print(result.fields?['nik']?.value); // akses field (OcrField)
  print(result.toJson());        // JSON map (flat fields)
} else {
  print(result.error?.code);
  print(result.error?.detail);
}
```

### Step M7 — Pakai UI siap pakai (`ocr_ui`)
```dart
import 'package:flutter/material.dart';
import 'package:ocr_core/ocr_core.dart';
import 'package:ocr_ui/ocr_ui.dart';

class ScanPage extends StatelessWidget {
  final OcrClient client;
  const ScanPage({super.key, required this.client});

  @override
  Widget build(BuildContext context) {
    return OcrScanScreen(
      client: client,
      onResult: (result) {
        if (result.success) {
          Navigator.pop(context, result);
        }
      },
    );
  }
}
```

`OcrScanScreen` mengembalikan `OcrResult` via callback `onResult`.

### Step M8 — Baca hasil JSON (untuk API/backend/logging)
```dart
final json = result.toJson();
// json['data']['confidence']
// json['data']['fields'] => { "npwp": "...", "name": "...", "registeredDate": "..." }
```

### Step M9 — Gunakan parser langsung (opsional)
Jika Anda sudah punya raw text OCR dan ingin parse manual:

```dart
import 'package:ocr_core/ocr_core.dart';

final analysis = DocumentAnalyzer.analyze(rawText);

final ktp = KtpParser.parse(rawText);        // KtpFields (typed)
final ktpJson = KtpParser.parseToJson(rawText); // Map<String, String> flat

final npwp = NpwpParser.parse(rawText);      // NpwpFields (typed)
final npwpJson = NpwpParser.parseToJson(rawText); // Map<String, String> flat
```

### Step M10 — Dispose
```dart
await client.dispose();
```

Panggil saat client tidak dipakai lagi (mis. app shutdown / scope selesai).

---

## 5. Contoh output per dokumen

### KTP (`ID_CARD`)
```json
{
  "confidence": 97.12,
  "documentType": "ID_CARD",
  "fields": {
    "nik": "3171234567890123",
    "name": "MIRA SETIAWAN",
    "birthPlaceDate": "JAKARTA, 18-02-1986",
    "gender": "PEREMPUAN",
    "address": "JL. MERDEKA NO. 10",
    "rtRw": "001/002",
    "religion": "ISLAM"
  }
}
```

### NPWP
```json
{
  "confidence": 99.58,
  "documentType": "NPWP",
  "fields": {
    "npwp": "09.254.294.3-407.000",
    "name": "KOJIB",
    "address": "JL.GATOT SUBROTO KAV.40-42 SELONG-KEBAYORAN BARU JAKARTA SELATAN-DKI JAKARTA",
    "registeredDate": "10-12-2000"
  }
}
```

---

## 6. Troubleshooting (umum)

| Gejala | Penyebab umum | Solusi |
|---|---|---|
| `fields` kosong / `documentType` `GENERIC` | Scan dipanggil ke cloud API mentah, atau teks OCR tidak terbaca jelas, atau parser tidak cocok | Pastikan lewat SDK/web host (`ocr_core` enrichment). Coba `forceCloud`/pencahayaan lebih baik, kirim `documentType` eksplisit (`KTP`/`NPWP`) |
| Web scanner timeout | `iframeUrl` salah, host tidak HTTPS, host tidak bisa load | Buka `iframeUrl` langsung di browser, cek console/CSP/mixed-content |
| 401 dari cloud | API key tidak terkirim / proxy salah | Pastikan proxy inject `Authorization: Bearer ...`; jangan expose key di browser prod |
| CORS error | `CORS_ALLOWED_ORIGINS` salah origin | Isi dengan origin **web host iframe** |
| Ganti kode web host tapi UI/output lama | Browser masih pakai bundle lama | `flutter build web --release` ulang + hard refresh cache |
| Ganti `documentType` di React tapi perilaku tidak berubah | Config hook ditangkap sekali per mount | Remount komponen scanner (`key={documentType}`) atau recreate bridge |
| On-device gagal, fallback cloud terus | Model manifest/CDN/wasm bermasalah | Cek URL `models.json`, SHA256, CDN CORS, asset `ort/` di web host |
| Field NPWP tertentu kosong (mis. `name`/`address`) | OCR tidak memberi label/teks baris tidak terbaca | Coba gambar lebih jelas; parser punya heuristik tapi tetap bergantung kualitas OCR |

---

## 7. Double-check sebelum commit (status saat panduan ini dibuat)

Sudah dicek:
- `flutter test` (`packages/ocr_core`): lulus (termasuk parser KTP/NPWP & format JSON flat).
- `npm run typecheck && npm run build` (`web-sdk-bridge`): lulus.
- `flutter analyze lib/main.dart` + `flutter build web --release` (`apps/web_host`): lulus.
- `npm run build` (`examples/react-demo`): lulus.
- `git status` menunjukkan perubahan hanya pada source/docs/test yang relevan; artefak build (`build/`, `dist/`) ter-ignore.

Hal yang perlu diperhatikan / keputusan tim:
- **Nama field NPWP tanggal terdaftar** saat ini: `registeredDate` (camelCase, konsisten dengan `birthPlaceDate`). Jika consumer butuh key `tgl_terdaftar`, perlu disepakati/ditambah mapping.
- **Cloud API** tetap mengembalikan `GENERIC/fields:null` (by design). Jangan jadikan endpoint cloud mentah sebagai sumber field KTP/NPWP.
- **`useOcrScanner` config capture-on-mount**: perubahan config (termasuk `documentType`) butuh remount. Demo sudah diperbaiki dengan `key={documentType}`.
- **Mobile (Android/iOS) belum divalidasi di device fisik** pada repo ini (juga tercatat di `docs/AUDIT.md`). Lakukan smoke test device sebelum release.
- **`forceCloud` default web host**: jika `OCR_INIT` tidak mengirim `forceCloud`, web host fallback ke `true` (cloud). Bridge resmi selalu mengirim field ini; custom integrasi postMessage harus tetap mengirimnya eksplisit.

Rekomendasi smoke test manual sebelum commit:
1. Jalankan cloud API + web host + react demo.
2. Scan KTP dengan `documentType=KTP` dan `AUTO` → pastikan `fields` flat + `confidence` top-level.
3. Scan NPWP dengan `documentType=NPWP` → pastikan `npwp/name/address/nik/registeredDate` sesuai.
4. Coba `forceCloud=true` dan mode hybrid.
5. Hard refresh browser setelah rebuild web host.
