# Provider maintenance

Tested and pinned baselines for the assistant's external providers and CLIs:

| Component | Baseline | Checked on / notes |
|---|---|---|
| `@anthropic-ai/claude-agent-sdk` | `0.3.330` | Pinned in [`package.json`](../Sources/PaperEditor/Assistant/package.json) (`package-lock.json`) |
| Codex CLI (`@openai/codex`) | `0.172` | Live test record in [`editor-and-assistant.md`](editor-and-assistant.md); schema baseline in [`codex-schema-projection.json`](../scripts/codex-schema-projection.json) (`codex-cli 0.174.0`) |
| Antigravity (`agy`) | `1.5.23` | Live test record in [`editor-and-assistant.md`](editor-and-assistant.md) |

Run [`provider-drift.sh`](../scripts/provider-drift.sh) locally. It needs `python3`, and `codex` on the PATH:

```bash
./scripts/provider-drift.sh                      # check the installed Codex
./scripts/provider-drift.sh --write-projection   # refresh the baseline when upgrading Codex
./scripts/provider-drift.sh --self-test          # test the check itself on made-up schemas (no Codex or network)
```

`--codex-schema <dir>` reads a schema already generated with `codex app-server generate-json-schema --experimental --out <dir>` instead of running Codex, and skips the version table. `--projection <path>` uses another baseline file.

## What is checked

Only the app-server methods and fields that `CodexTransport.swift` uses, listed in tables at the top of the script's schema check:

- **What Tango sends** (requests, and its answers to Codex's requests) is kept as sample messages, which the schema must still accept.
- **What Tango reads** (notifications such as `thread/tokenUsage/updated`, tool calls and responses) is kept as field paths. Their types are in `codex-schema-projection.json`.
- **Every request Codex can make** (`allServerRequestMethods`) is in the projection too, used or not: a new one needs a decision about how Tango answers it.

`config/read` is checked by name only. The app does not send it; it is how the MCP settings are read back by hand. Keys the transport only falls back to when a tracked one is missing are not tracked.

When `CodexTransport.swift` starts or stops using a method or field, change the tables and run `--write-projection`.

## Exit status

The script exits non-zero when:

- a method or field Tango uses is gone;
- a field Tango reads can have a new type, or can now be null or left out;
- Codex no longer takes a value Tango sends, or requires one Tango does not send;
- `allServerRequestMethods` gains or loses a method;
- `codex --version` or the schema generation fails or takes more than 30 seconds;
- a schema file or the baseline is missing or cannot be read, or the baseline lacks a tracked field;
- `--write-projection` has no Codex and no `--codex-schema`, or the schema lacks something Tango uses (the baseline is then left as it was);
- a `--self-test` case fails, or a flag is unknown.

It exits 0 when Codex only adds optional fields, or changes fields Tango does not use. The version table is informational: a version that differs or cannot be looked up does not change the status. With no Codex installed and no `--codex-schema`, it says that nothing was checked and exits 0.

Shipped model IDs are not compared with the providers' live `/models` lists. That check is deferred until `papertool` can print the IDs the app ships, so that no script has to read them out of Swift source.
