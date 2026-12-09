# Provider maintenance

Tested and pinned baselines for the assistant's external providers and CLIs:

| Component | Baseline | Checked on / notes |
|---|---|---|
| `@anthropic-ai/claude-agent-sdk` | `0.3.330` | Pinned in [`package.json`](../Sources/PaperEditor/Assistant/package.json) (`package-lock.json`) |
| Codex CLI (`@openai/codex`) | `0.172` | Live test record in [`editor-and-assistant.md`](editor-and-assistant.md); schema baseline in [`codex-schema-projection.json`](../scripts/codex-schema-projection.json) (`codex-cli 0.174.0`) |
| Antigravity (`agy`) | `1.5.23` | Live test record in [`editor-and-assistant.md`](editor-and-assistant.md) |

Run [`provider-drift.sh`](../scripts/provider-drift.sh) locally. The version table is informational; exit status reflects Codex app-server schema projection drift (generated with `--experimental` so `dynamicTools` is included) and missing shipped model IDs when `--models` is passed with API keys in env:

```bash
./scripts/provider-drift.sh
./scripts/provider-drift.sh --models
```

To intentionally refresh `scripts/codex-schema-projection.json` when upgrading Codex:

```bash
./scripts/provider-drift.sh --write-projection
```
