// Ekstensi `.js` disengaja: output ESM harus bisa di-resolve langsung oleh
// Node (`node --test`) tanpa bundler, sementara TypeScript tetap memetakan
// `./X.js` ke `./X.ts` saat compile.
export * from './OcrScannerBridge.js';
export * from './useOcrScanner.js';
