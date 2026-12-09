# QuickJS (quickjs-ng), vendored

The JavaScript engine the web player runs scripts in (`../PaperScriptQuickJS`). MIT licensed:
`LICENSE` (Fabrice Bellard, Charlie Gordon, Ben Noordhuis, Saúl Ibarra Corretgé and the
quickjs-ng contributors).

- **Version:** quickjs-ng **v0.18.0** (tag `v0.18.0`, commit `d7215b0`), from
  https://github.com/quickjs-ng/quickjs.
- **What is here:** the core engine only, unchanged: `quickjs.c`, `libregexp.c`,
  `libunicode.c`, `dtoa.c` and the headers they include (`include/quickjs.h`, `cutils.h`,
  `list.h`, `dtoa.h`, `libregexp*.h`, `libunicode*.h`, `quickjs-atom.h`, `quickjs-opcode.h`,
  `quickjs-c-atomics.h`, `builtin-*.h`). No `quickjs-libc` (no `std` or `os` module: nothing
  reaches files, processes or the network), no `qjs`/`qjsc`, no tests.
- **Ours:** `tango_quickjs.c` and `include/tango_quickjs.h`: what Swift needs that the header
  gives only as macros, a counting allocator (a limit per runtime and for all together), the
  time limit's interrupt handler and clock, and the stack measured at each entry.
- **Settings** (`Web/Package.swift`): `_GNU_SOURCE`, `QUICKJS_NG_BUILD`, `NDEBUG` in release,
  warnings off, `-O2` in debug builds too. It builds for wasm32-wasi with wasi-libc as it is:
  no `_WASI_EMULATED_SIGNAL` or process clocks are needed without `quickjs-libc`.

## Updating

```bash
git clone --depth 1 --branch vX.Y.Z https://github.com/quickjs-ng/quickjs /tmp/quickjs
cd /tmp/quickjs && cp quickjs.c libregexp.c libunicode.c dtoa.c cutils.h list.h dtoa.h \
  libregexp.h libregexp-opcode.h libunicode.h libunicode-table.h quickjs-atom.h quickjs-opcode.h \
  quickjs-c-atomics.h builtin-*.h LICENSE <repo>/Web/Sources/CQuickJS/
cp quickjs.h <repo>/Web/Sources/CQuickJS/include/
```

Add any new header `quickjs.c` includes, update the version above, then run
`swift test --package-path Web --scratch-path Web/.build-mac` (QuickJS against JavaScriptCore,
`Web/Tests/ScriptConformanceTests`) and `scripts/build-web.sh` + `npm test` in `Web/player`.
