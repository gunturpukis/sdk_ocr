#!/usr/bin/env node
// Copy onnxruntime-web (pinned) into apps/web_host/web/ort/ so the Flutter
// web host can load ort + its .wasm companions from a RELATIVE path.
//
// Why: web/index.html must not hardcode http://localhost:9090 (breaks on
// HTTPS production / mixed content). Path relatif `ort/` mengikuti <base
// href> hasil `flutter build web`, sehingga aman di origin & sub-path apa pun.
//
// Usage:
//   node tool/fetch_ort.mjs             # download via npm pack jika belum ada
//   node tool/fetch_ort.mjs --force     # paksa salin ulang
//   ORT_VERSION=1.20.1 node tool/fetch_ort.mjs
//   ORT_DIST=/path/ke/onnxruntime-web/dist node tool/fetch_ort.mjs
import { cpSync, existsSync, mkdtempSync, readdirSync, rmSync, mkdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";
import path from "node:path";

const appDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const destDir = path.join(appDir, "web", "ort");
const version = process.env.ORT_VERSION ?? "1.20.1";
const force = process.argv.includes("--force");

const hasOrt = existsSync(path.join(destDir, "ort.min.js"));
if (hasOrt && !force) {
  console.log(`[fetch-ort] ${destDir} sudah berisi ort.min.js — skip (pakai --force untuk salin ulang).`);
  process.exit(0);
}

mkdirSync(destDir, { recursive: true });

// Hanya file yang benar-benar dipakai runtime: loader UMD + pasangan
// .mjs/.wasm. Source map, varian webgpu/webgl, dan bundle lain tidak ikut
// supaya folder build tidak membengkak ~96MB.
const NEEDED = /^(ort\.min\.js|ort-wasm-[^/]+\.(mjs|wasm))$/;

function copyDist(srcDir) {
  rmSync(destDir, { recursive: true, force: true });
  mkdirSync(destDir, { recursive: true });
  let copied = 0;
  for (const name of readdirSync(srcDir)) {
    if (!NEEDED.test(name)) continue;
    cpSync(path.join(srcDir, name), path.join(destDir, name));
    copied++;
  }
  if (!existsSync(path.join(destDir, "ort.min.js"))) {
    throw new Error(`ort.min.js tidak ditemukan di ${srcDir}`);
  }
  console.log(`[fetch-ort] Tersalin ${copied} file dari ${srcDir}`);
}

// 1) Sumber eksplisit via env.
if (process.env.ORT_DIST) {
  copyDist(path.resolve(process.env.ORT_DIST));
  process.exit(0);
}

// 2) node_modules lokal (monorepo / app yang sudah install ort).
const localDist = path.join(appDir, "node_modules", "onnxruntime-web", "dist");
if (existsSync(localDist)) {
  copyDist(localDist);
  process.exit(0);
}

// 3) Download lewat `npm pack` (butuh network sekali saja).
const tmp = mkdtempSync(path.join(tmpdir(), "ort-fetch-"));
try {
  console.log(`[fetch-ort] Mengunduh onnxruntime-web@${version} via npm pack...`);
  const pack = spawnSync("npm", ["pack", `onnxruntime-web@${version}`, "--pack-destination", tmp], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "inherit"],
  });
  if (pack.status !== 0) {
    throw new Error("npm pack gagal — cek koneksi/npm registry.");
  }
  const tgz = pack.stdout.trim().split("\n").pop();
  const extract = spawnSync("tar", ["-xzf", path.join(tmp, tgz), "-C", tmp], { stdio: "inherit" });
  if (extract.status !== 0) {
    throw new Error("Ekstraksi tarball gagal.");
  }
  copyDist(path.join(tmp, "package", "dist"));
} finally {
  rmSync(tmp, { recursive: true, force: true });
}

console.log(`[fetch-ort] Selesai → ${destDir}`);
console.log("[fetch-ort] Sekarang `flutter build web` akan menyertakan web/ort/ ke build output.");
