# tango for Claude Code

Sketch a screen that lives in your code in tango, play with it, and carry the changes back.

```bash
claude --plugin-dir /path/to/tango/Integrations/claude-code
```

The plugin (named `tango`) adds two commands and connects Claude Code to tango's MCP server:

- `/tango:sketch ProfileScreen.swift` builds the screen in tango from your code, in a new document unless the open one is empty.
- Change what you like in tango: spacing, colors, and above all how things move.
- `/tango:apply` writes what you changed into the code, for you to review as a diff. It does not commit.

tango must be running, with "Let coding agents control tango" on in Settings > Agents (it is on unless switched off). The app never reads your code; the agent does, and the code stays the source of truth.

The plugin expects the server at `http://127.0.0.1:47821/mcp` (`.mcp.json`). If another app holds that port, tango takes the next free one up to 47830; Settings > Agents shows the address in use, and a command for connecting to it.

Codex and other agents: connect the MCP server (`codex mcp add tango --url http://127.0.0.1:47821/mcp`) and ask in words; the server's `get_reference` (topic `sketch`) explains both steps.
