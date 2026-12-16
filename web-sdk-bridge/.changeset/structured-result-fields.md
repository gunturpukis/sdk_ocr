---
"@gunturpukis/ocr-scanner-react": minor
---

Hasil scan kini membawa data terstruktur: `data.documentType` terdeteksi
client-side (KTP/paspor/SIM), `data.fields` berisi key-value per baris
(dengan `line` untuk trace balik ke `rawText`), dan `data.boundingBoxes`
berisi kotak teks dengan `field` yang dipetakan. Tipe `OcrBoundingBox`
ditambahkan ke payload. Import internal memakai ekstensi `.js` supaya
`dist/` bisa di-resolve langsung oleh Node (dipakai unit test bridge).
