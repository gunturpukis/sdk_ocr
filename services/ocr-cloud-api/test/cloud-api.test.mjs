import test from "node:test";
import assert from "node:assert/strict";

import { toUnifiedResponse, buildUnifiedFailure } from "../src/unified-response.mjs";
import { authMiddleware, getConfiguredKeys } from "../src/auth-middleware.mjs";

function fakeRes() {
  const res = {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(payload) {
      this.body = payload;
      return this;
    },
  };
  return res;
}

test("toUnifiedResponse sukses memakai kontrak unified", () => {
  const unified = toUnifiedResponse({ text: "HELLO", confidence: 0.97 }, 42);

  assert.equal(unified.success, true);
  assert.equal(unified.data.documentType, "GENERIC");
  assert.equal(unified.data.rawText, "HELLO");
  assert.equal(unified.data.fields, null);
  assert.equal(unified.meta.source, "cloud");
  assert.equal(unified.meta.processingTimeMs, 42);
  assert.ok(Math.abs(unified.data.confidence - 97) < 1e-9);
});

test("toUnifiedResponse menolak teks kosong / confidence rendah", () => {
  const original = process.env.MIN_CONFIDENCE;
  process.env.MIN_CONFIDENCE = "50";
  try {
    const empty = toUnifiedResponse({ text: "", confidence: 0.9 }, 1);
    assert.equal(empty.success, false);
    assert.equal(empty.error.code, "LOW_CONFIDENCE_OR_NO_TEXT");

    const low = toUnifiedResponse({ text: "ABC", confidence: 0.2 }, 1);
    assert.equal(low.success, false);
  } finally {
    if (original === undefined) delete process.env.MIN_CONFIDENCE;
    else process.env.MIN_CONFIDENCE = original;
  }
});

test("buildUnifiedFailure mempertahankan bentuk data/meta", () => {
  const failure = buildUnifiedFailure({ code: "PROCESSING_FAILED", detail: "boom", processingTimeMs: 5 });
  assert.equal(failure.success, false);
  assert.equal(failure.data, null);
  assert.equal(failure.meta.source, "cloud");
  assert.deepEqual(failure.error, { code: "PROCESSING_FAILED", detail: "boom" });
});

test("getConfiguredKeys menggabungkan OCR_API_KEYS dan OCR_API_KEY tanpa duplikat", () => {
  const keys = getConfiguredKeys({
    OCR_API_KEYS: "new-1, new-2,",
    OCR_API_KEY: "legacy,new-1",
  });
  assert.deepEqual(keys.sort(), ["legacy", "new-1", "new-2"]);
});

test("authMiddleware menerima key mana pun yang terdaftar", () => {
  const original = { keys: process.env.OCR_API_KEYS, key: process.env.OCR_API_KEY };
  process.env.OCR_API_KEYS = "key-baru";
  process.env.OCR_API_KEY = "key-lama";
  try {
    for (const key of ["key-baru", "key-lama"]) {
      let called = false;
      const req = { headers: { authorization: `Bearer ${key}` } };
      const res = fakeRes();
      authMiddleware(req, res, () => {
        called = true;
      });
      assert.equal(called, true, `key ${key} harus diterima`);
      assert.equal(typeof req.apiKeyId, "string");
      assert.equal(req.apiKeyId.length, 8);
      assert.notEqual(req.apiKeyId, key);
    }
  } finally {
    if (original.keys === undefined) delete process.env.OCR_API_KEYS;
    else process.env.OCR_API_KEYS = original.keys;
    if (original.key === undefined) delete process.env.OCR_API_KEY;
    else process.env.OCR_API_KEY = original.key;
  }
});

test("authMiddleware menolak key salah/hilang dengan kontrak unified", () => {
  const original = process.env.OCR_API_KEYS;
  const originalLegacy = process.env.OCR_API_KEY;
  process.env.OCR_API_KEYS = "secret";
  delete process.env.OCR_API_KEY;
  try {
    for (const headers of [{}, { authorization: "Bearer salah" }, { authorization: "Basic x" }]) {
      const res = fakeRes();
      authMiddleware({ headers }, res, () => assert.fail("next() tidak boleh dipanggil"));
      assert.equal(res.statusCode, 401);
      assert.equal(res.body.success, false);
      assert.equal(res.body.error.code, "INVALID_API_KEY");
      assert.equal(res.body.meta.source, "cloud");
    }
  } finally {
    if (original === undefined) delete process.env.OCR_API_KEYS;
    else process.env.OCR_API_KEYS = original;
    if (originalLegacy === undefined) delete process.env.OCR_API_KEY;
    else process.env.OCR_API_KEY = originalLegacy;
  }
});

test("authMiddleware fail-closed saat server tidak punya key", () => {
  const original = { keys: process.env.OCR_API_KEYS, key: process.env.OCR_API_KEY };
  delete process.env.OCR_API_KEYS;
  delete process.env.OCR_API_KEY;
  try {
    const res = fakeRes();
    authMiddleware({ headers: { authorization: "Bearer apa-saja" } }, res, () =>
      assert.fail("next() tidak boleh dipanggil"),
    );
    assert.equal(res.statusCode, 500);
    assert.equal(res.body.error.code, "SERVER_MISCONFIGURED");
  } finally {
    if (original.keys === undefined) delete process.env.OCR_API_KEYS;
    else process.env.OCR_API_KEYS = original.keys;
    if (original.key === undefined) delete process.env.OCR_API_KEY;
    else process.env.OCR_API_KEY = original.key;
  }
});
