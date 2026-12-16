import test from "node:test";
import assert from "node:assert/strict";

// --- Fake DOM minimal (tanpa jsdom) ---------------------------------------
// Bridge hanya menyentuh window.location, window.addEventListener/remove,
// document.createElement/body.appendChild, dan iframe.contentWindow.
const listeners = new Set();
const sentToIframe = [];
let lastIframe = null;

globalThis.window = {
  location: { origin: "https://host.example" },
  addEventListener: (type, fn) => {
    if (type === "message") listeners.add(fn);
  },
  removeEventListener: (type, fn) => {
    if (type === "message") listeners.delete(fn);
  },
};

globalThis.document = {
  createElement: () => {
    const iframe = {
      src: "",
      style: {},
      allow: "",
      allowFullscreen: false,
      title: "",
      removed: false,
      contentWindow: {
        postMessage: (data, origin) => sentToIframe.push({ data, origin }),
      },
      remove() {
        this.removed = true;
        if (lastIframe === this) lastIframe = null;
      },
    };
    lastIframe = iframe;
    return iframe;
  },
  body: { appendChild: () => {} },
};

/** Kirim event `message` ke semua listener bridge yang aktif. */
function dispatch({ origin, source, data }) {
  for (const listener of [...listeners]) {
    listener({ origin, source, data: JSON.stringify(data) });
  }
}

const { OcrScannerBridge } = await import("../dist/index.js");

const baseConfig = {
  iframeUrl: "https://scan.example/",
  proxyBaseUrl: "https://proxy.example",
  modelManifestUrl: "https://cdn.example/models.json",
  initTimeoutMs: 500,
};

test("constructor menolak iframeUrl yang bukan URL valid", () => {
  assert.throws(() => new OcrScannerBridge({ ...baseConfig, iframeUrl: "bukan-url" }), /bukan URL yang valid/);
});

test("open() menyisipkan hostOrigin dan mengirim OCR_INIT ke origin iframe saja", async () => {
  listeners.clear();
  sentToIframe.length = 0;

  const bridge = new OcrScannerBridge(baseConfig);
  const pending = bridge.open();

  assert.ok(lastIframe, "iframe dibuat");
  assert.match(lastIframe.src, /^https:\/\/scan\.example\/\?hostOrigin=https%3A%2F%2Fhost\.example$/);
  assert.equal(lastIframe.allow, "camera; fullscreen");
  assert.equal(lastIframe.allowFullscreen, true);

  dispatch({
    origin: "https://scan.example",
    source: lastIframe.contentWindow,
    data: { type: "OCR_HOST_READY" },
  });

  assert.equal(sentToIframe.length, 1);
  const initMessage = JSON.parse(sentToIframe[0].data);
  assert.equal(initMessage.type, "OCR_INIT");
  assert.equal(initMessage.baseUrl, baseConfig.proxyBaseUrl);
  assert.equal(sentToIframe[0].origin, "https://scan.example");

  dispatch({
    origin: "https://scan.example",
    source: lastIframe.contentWindow,
    data: { type: "OCR_RESULT", payload: { success: true } },
  });
  assert.deepEqual(await pending, { success: true });
});

test("pesan dari origin/source lain diabaikan", async () => {
  listeners.clear();
  sentToIframe.length = 0;

  const bridge = new OcrScannerBridge(baseConfig);
  const pending = bridge.open();

  // Origin salah, source benar → harus diabaikan.
  dispatch({ origin: "https://evil.example", source: lastIframe.contentWindow, data: { type: "OCR_CANCELLED" } });
  // Origin benar, source beda → juga diabaikan.
  dispatch({ origin: "https://scan.example", source: { other: true }, data: { type: "OCR_CANCELLED" } });
  assert.equal(listeners.size, 1, "listener tetap aktif setelah pesan ditolak");

  const payload = { success: false, data: { rawText: "" } };
  dispatch({ origin: "https://scan.example", source: lastIframe.contentWindow, data: { type: "OCR_RESULT", payload } });
  assert.deepEqual(await pending, payload);
});

test("OCR_RESULT melepas iframe dan listener", async () => {
  listeners.clear();
  const bridge = new OcrScannerBridge(baseConfig);
  const pending = bridge.open();
  const iframe = lastIframe;

  dispatch({
    origin: "https://scan.example",
    source: iframe.contentWindow,
    data: { type: "OCR_RESULT", payload: { success: true } },
  });
  await pending;

  assert.equal(iframe.removed, true);
  assert.equal(listeners.size, 0);
});

test("timeout menolak open() dengan pesan jelas", async () => {
  listeners.clear();
  const bridge = new OcrScannerBridge({ ...baseConfig, initTimeoutMs: 20 });
  await assert.rejects(bridge.open(), /timeout setelah 0s/);
  assert.equal(listeners.size, 0);
});

test("close() menolak open() yang masih pending", async () => {
  listeners.clear();
  const bridge = new OcrScannerBridge(baseConfig);
  const pending = bridge.open();
  bridge.close();
  await assert.rejects(pending, /ditutup sebelum ada hasil/);
});

test("open() dua kali berturut-turut ditolak selama scanner terbuka", async () => {
  listeners.clear();
  const bridge = new OcrScannerBridge(baseConfig);
  const pending = bridge.open();
  await assert.rejects(bridge.open(), /sudah terbuka/);
  bridge.close();
  await assert.rejects(pending, /ditutup sebelum ada hasil/);
});
