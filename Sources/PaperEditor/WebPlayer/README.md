# WebPlayer (build output)

What a shared prototype's page inlines (`SharePage`, `docs/web-player.md`): `player.js`
(the web player, `Web/player`), `engine.wasm` (PaperModel and PaperEngine for WebAssembly,
`Web/Package.swift`) and `qr.js` (`Web/page/qr.js`). `scripts/build-web.sh` builds and
copies them here; they are not in git. PaperEditor carries this folder as a resource
(`Package.swift`), so the app and papertool find them with `Bundle.module`. Without them,
File > Share as HTML… says to run the script.
