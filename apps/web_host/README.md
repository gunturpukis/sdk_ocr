# ocr_web_host

Flutter Web entrypoint yang di-embed sebagai `<iframe>` full-screen oleh
`web-sdk-bridge` (`@gunturpukis/ocr-scanner-react`). Host ini menerima config
lewat `postMessage` (`OCR_INIT`), menjalankan `OcrClient` (hybrid on-device +
cloud fallback), lalu mengirim `OCR_RESULT` kembali ke parent.

## Menjalankan lokal

```bash
# 1) Sekali saja: self-host onnxruntime-web ke web/ort/ (gitignored).
node tool/fetch_ort.mjs

# 2) Jalankan (models server :9090 harus hidup untuk download models.json/.ort).
flutter run -d web-server --web-port 8080
```

Build produksi:

```bash
node tool/fetch_ort.mjs          # pastikan web/ort/ terisi
flutter build web --release      # hasil: build/web/
```

Hosting `build/web/` di HTTPS, lalu pakai URL-nya sebagai `iframeUrl` di SDK.

## Endpoint model

- `modelManifestUrl` dikirim host parent lewat `OCR_INIT` (tidak hardcoded).
- ort + wasm di-load **relatif** dari `ort/` — aman untuk sub-path dan HTTPS
  (tidak ada `http://localhost` tertanam).

## Keamanan postMessage

Host membaca query param `?hostOrigin=<origin parent>` yang disisipkan bridge.
Semua pesan masuk divalidasi terhadap origin itu, dan semua balasan (termasuk
`OCR_RESULT`) dikirim dengan `targetOrigin` persis origin tersebut — bukan
`'*'`. Tanpa param (dibuka langsung untuk dev), host mengunci origin pesan
pertama dan mencetak peringatan.

## Test hook (dev)

- `OCR_SCAN` — scan gambar sintetis tanpa dialog kamera.
- `OCR_BENCH` — jalankan benchmark latency/confidence.

Keduanya dijalankan langsung dari state app (bukan dari widget), jadi tetap
jalan walau tab/iframe sedang hidden — kondisi saat browser menahan
`requestAnimationFrame` sehingga Flutter tidak membuat frame sama sekali.
Perintah yang datang saat scan lain berjalan akan diantre, dan setiap
kegagalan dibalas `OCR_ERROR` (tidak pernah diam).

Kirim dari console parent:
```js
document.querySelector('iframe').contentWindow.postMessage(
  JSON.stringify({ type: 'OCR_SCAN' }), 'http://localhost:8080',
);
```
