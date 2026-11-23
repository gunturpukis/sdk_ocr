---
"@gunturpukis/ocr-scanner-react": minor
---

Harden the iframe handshake: the bridge now appends `?hostOrigin=<parent origin>`
to the iframe URL, and the Flutter web host validates every incoming
`postMessage` against that origin and replies only to it (no more
`targetOrigin: '*'` for scan results). Also allow `fullscreen` on the iframe.
