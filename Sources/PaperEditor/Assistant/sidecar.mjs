// The tango assistant's link to Claude.
//
// The app starts this with Node and exchanges one JSON object per line:
//   app  -> here : {type:"start", systemPrompt, tools, model?, effort?, fast?, agents?, questions?, apiKey?}
//                  (agents: the tools include those for handing work to agents, whose answers
//                   take as long as the agents do)
//                  (tools: [{name, description, inputSchema}], the JSON Schemas the app
//                   gives outside agents, `ChatRequest.sidecarTools`)
//                  {type:"effort", effort}   (null goes back to the model's default)
//                  {type:"fast", on}         (fast mode: the same model, quicker, at a premium)
//                  {type:"user", text, images?: [{label, data, mediaType}]}
//                  {type:"tool_result", id, text, images?, isError?}
//                  {type:"interrupt"}
//   here -> app  : {type:"model", model}
//                  {type:"text", delta}
//                  {type:"thinking"}                  (the model began to think)
//                  {type:"thought", delta}            (what it thought, when the model shows it)
//                  {type:"tool_start", name, useId}   (the model began to write a call)
//                  {type:"tool_item", name, useId, item}   (one operation or step of it, written out)
//                  {type:"tool_call", id, name, input, useId?}   (useId: the call that was written)
//                  {type:"tool_abandoned", useId}     (a written call that never reached the app,
//                                                      such as one the SDK found malformed)
//                  {type:"fast", state, reason?}      (state: "on", "off" or "cooldown"; reason: why
//                                                      fast mode cannot serve, in the SDK's word)
//                  {type:"usage", used, input?, cached?, output?, limit?}
//                  {type:"done"}
//                  {type:"error", message}
//
// The model has no tools of its own here: no files, no shell. Its only tools are the ones
// the app sends in `start`, and each one is answered by the app, which runs it on the open
// document.

import { createInterface } from "node:readline";
import { createSdkMcpServer, query, tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";

const send = (message) => process.stdout.write(JSON.stringify(message) + "\n");

// On macOS a pipe is written asynchronously: exiting at once would lose the last messages
// (the error and `done`), so the exit waits for what was written to be flushed.
let exiting = false;
function exit(code) {
  if (exiting) return;
  exiting = true;
  process.stdout.write("", () => process.exit(code));
}

// Tool calls waiting for the app's answer.
const waiting = new Map();
let nextCall = 1;

// Calls the model has written whose answer the app has not been asked for yet, so a call
// can be matched with the one the app watched being written.
const written = []; // {useId, name, text}

// Matches a call with the one that was written: by the tool-use id Claude Code passes along
// (`_meta["claudecode/toolUseId"]`), which is the call's own and never another's; only
// without one, by the same input whatever the order of its keys, else the oldest written
// call of that name.
function claim(name, input, toolUseId) {
  if (toolUseId) {
    const at = written.findIndex((call) => call.useId === toolUseId);
    if (at >= 0) written.splice(at, 1);
    return toolUseId;
  }
  const json = canonical(input);
  let at = written.findIndex((call) => call.name === name && sameJSON(call.text, json));
  if (at < 0) at = written.findIndex((call) => call.name === name);
  if (at < 0) return undefined;
  return written.splice(at, 1)[0].useId;
}

// JSON with every object's keys sorted, so two inputs that differ only in key order match.
function canonical(value) {
  return JSON.stringify(value, (key, inner) =>
    inner && typeof inner === "object" && !Array.isArray(inner)
      ? Object.fromEntries(Object.keys(inner).sort().map((name) => [name, inner[name]]))
      : inner,
  );
}

function sameJSON(text, json) {
  try {
    return canonical(JSON.parse(text)) === json;
  } catch {
    return false;
  }
}

function askApp(name, input, toolUseId) {
  const id = `call-${nextCall++}`;
  const useId = claim(name, input, toolUseId);
  return new Promise((resolve) => {
    waiting.set(id, resolve);
    send({ type: "tool_call", id, name, input, useId });
  });
}

function forward(name) {
  return async (input, extra) => {
    const toolUseId = extra?._meta?.["claudecode/toolUseId"];
    const answer = await askApp(name, input, typeof toolUseId === "string" ? toolUseId : undefined);
    const content = [{ type: "text", text: answer.text ?? "" }];
    const types = Array.isArray(answer.imageMediaTypes) ? answer.imageMediaTypes : [];
    for (const [i, image] of (answer.images ?? []).entries()) {
      const data = typeof image === "string" ? image : image?.data ?? "";
      const mimeType = (typeof image === "object" ? image?.mediaType : undefined) ?? types[i] ?? "image/png";
      content.push({ type: "image", data, mimeType });
    }
    return { content, isError: Boolean(answer.isError) };
  };
}

// The Agent SDK takes a tool's input as a Zod shape. The app sends JSON Schema, of the few
// kinds its tools use: objects, lists, text, numbers, whole numbers, yes or no, and lists of
// text choices. An object with no properties is any object (an operation); one with
// properties keeps keys it does not list, so nothing the model sends is dropped on the way.
function zodOf(schema = {}) {
  let type;
  if (Array.isArray(schema.enum) && schema.enum.length > 0 && schema.enum.every((v) => typeof v === "string")) {
    type = z.enum(schema.enum);
  } else {
    switch (schema.type) {
      case "string": type = z.string(); break;
      case "number": type = z.number(); break;
      case "integer": type = z.number().int(); break;
      case "boolean": type = z.boolean(); break;
      case "array": type = z.array(schema.items ? zodOf(schema.items) : z.any()); break;
      case "object":
        type = schema.properties && Object.keys(schema.properties).length > 0
          ? z.looseObject(shapeOf(schema))
          : z.record(z.string(), z.any());
        break;
      default: type = z.any();
    }
  }
  return schema.description ? type.describe(schema.description) : type;
}

function shapeOf(schema = {}) {
  const required = new Set(schema.required ?? []);
  return Object.fromEntries(
    Object.entries(schema.properties ?? {}).map(([name, inner]) => {
      const type = zodOf(inner);
      return [name, required.has(name) ? type : type.optional()];
    }),
  );
}

function server(tools) {
  return createSdkMcpServer({
    name: "paper",
    version: "1.0.0",
    tools: tools.map((t) => tool(t.name, t.description ?? "", shapeOf(t.inputSchema), forward(t.name))),
  });
}

// What the person types, handed to the SDK as it arrives.
const pending = [];
let wake = null;
let closed = false;

async function* prompts() {
  while (!closed) {
    if (pending.length === 0) await new Promise((resolve) => (wake = resolve));
    while (pending.length > 0) {
      yield { type: "user", message: { role: "user", content: pending.shift() }, parent_tool_use_id: null };
    }
  }
}

let conversation = null;
// What was last said about fast mode, so it is said once; forgotten when the app changes
// the setting, which has forgotten it too and needs telling again.
let saidFast = "";

// A tool call's input arrives as pieces of JSON while the model writes it, which for a big
// batch takes a minute. This follows the pieces and hands over each object of the
// call's list (`operations` or `steps`) the moment it is complete, so the app can say what
// is being planned before the call itself arrives.
class ItemScanner {
  constructor(onItem) {
    this.onItem = onItem;
    this.text = "";
    this.at = 0;
    this.depth = 0;
    this.inString = false;
    this.escaped = false;
    this.start = -1;
  }

  add(piece) {
    this.text += piece;
    for (; this.at < this.text.length; this.at++) {
      const c = this.text[this.at];
      if (this.inString) {
        if (this.escaped) this.escaped = false;
        else if (c === "\\") this.escaped = true;
        else if (c === '"') this.inString = false;
      } else if (c === '"') {
        this.inString = true;
      } else if (c === "{" || c === "[") {
        this.depth++;
        // The input is {"operations": [ {…}, … ]}: an item is an object two levels in.
        if (c === "{" && this.depth === 3) this.start = this.at;
      } else if (c === "}" || c === "]") {
        if (c === "}" && this.depth === 3 && this.start >= 0) {
          try {
            this.onItem(JSON.parse(this.text.slice(this.start, this.at + 1)));
          } catch {}
          this.start = -1;
        }
        this.depth--;
      }
    }
  }
}

const shortName = (name) => String(name ?? "").replace(/^mcp__paper__/, "");

async function run(start) {
  // Without an API key in its environment the SDK uses this Mac's Claude login. A key is
  // used only when the app sends one (the person chose it in Settings), never one that
  // happens to be in the environment.
  const env = { ...process.env };
  delete env.ANTHROPIC_API_KEY;
  if (start.apiKey) env.ANTHROPIC_API_KEY = start.apiKey;
  // A call that waits for agents, or for the person to answer a question, stays open for
  // many minutes: far longer than the SDK gives a tool by default before it takes the call
  // for lost.
  if (start.agents || start.questions) {
    env.CLAUDE_CODE_STREAM_CLOSE_TIMEOUT = String(4 * 60 * 60 * 1000);
    env.MCP_TOOL_TIMEOUT = String(4 * 60 * 60 * 1000);
  }

  if (!Array.isArray(start.tools) || start.tools.length === 0) throw new Error("The app sent no tools.");
  const options = {
    systemPrompt: start.systemPrompt,
    mcpServers: { paper: server(start.tools) },
    tools: [],
    allowedTools: ["mcp__paper__*"],
    permissionMode: "dontAsk",
    settingSources: [],
    includePartialMessages: true,
    maxTurns: start.agents ? 200 : 80,
    env,
  };
  if (start.model) options.model = start.model;
  if (start.effort) options.effort = start.effort;
  if (start.fast) options.settings = { fastMode: true };

  // Whether fast mode is serving, said when it changes: asking for it is not getting it
  // (a model without one, an account without extra usage, a rest after a rate limit).
  const sayFast = (message) => {
    if (message.fast_mode_state === undefined) return;
    const state = message.fast_mode_state;
    const reason = state === "cooldown" ? "cooldown" : (message.fast_mode_disabled_reason ?? null);
    const said = `${state}:${reason}`;
    if (said === saidFast) return;
    saidFast = said;
    send({ type: "fast", state, reason });
  };

  conversation = query({ prompt: prompts(), options });
  let wroteText = false;
  let primaryModel = start.model || null;
  let lastInputTokens = 0;
  let lastCachedTokens = 0;
  let lastOutputTokens = 0;
  let knownContextWindow = null;
  // Tool calls being written, by their place in the message.
  const writing = new Map();
  for await (const message of conversation) {
    if (message.type === "system" && message.subtype === "init") sayFast(message);
    if (message.type === "result") sayFast(message);
    if (message.type === "system" && message.subtype === "init" && message.model) {
      primaryModel = message.model;
      send({ type: "model", model: message.model });
    } else if (message.type === "stream_event") {
      const event = message.event;
      const isTopLevel = !message.parent_tool_use_id;
      if (event.type === "message_start") {
        writing.clear();
        const u = isTopLevel ? event.message?.usage : null;
        if (u && typeof u === "object") {
          const base = Number(u.input_tokens) || 0;
          const write = Number(u.cache_creation_input_tokens) || 0;
          const read = Number(u.cache_read_input_tokens) || 0;
          const out = Number(u.output_tokens) || 0;
          lastInputTokens = base + write + read;
          lastCachedTokens = read;
          lastOutputTokens = out;
          const used = lastInputTokens + lastOutputTokens;
          if (used > 0) {
            const payload = { type: "usage", used, input: lastInputTokens, output: lastOutputTokens };
            if (lastCachedTokens > 0) payload.cached = lastCachedTokens;
            if (knownContextWindow > 0) payload.limit = knownContextWindow;
            send(payload);
          }
        }
      }
      if (event.type === "message_delta") {
        const u = isTopLevel ? event.usage : null;
        if (u && typeof u === "object" && Number.isFinite(Number(u.output_tokens))) {
          lastOutputTokens = Number(u.output_tokens) || 0;
          const used = lastInputTokens + lastOutputTokens;
          if (used > 0) {
            const payload = { type: "usage", used, input: lastInputTokens, output: lastOutputTokens };
            if (lastCachedTokens > 0) payload.cached = lastCachedTokens;
            if (knownContextWindow > 0) payload.limit = knownContextWindow;
            send(payload);
          }
        }
      }
      if (event.type === "content_block_start") {
        const block = event.content_block;
        if (block?.type === "thinking" || block?.type === "redacted_thinking") send({ type: "thinking" });
        if (block?.type === "tool_use") {
          const name = shortName(block.name);
          const useId = block.id;
          send({ type: "tool_start", name, useId });
          const call = { useId, name, text: "" };
          written.push(call);
          const scanner = new ItemScanner((item) => send({ type: "tool_item", name, useId, item }));
          writing.set(event.index, { call, scanner });
        }
      }
      if (event.type === "content_block_delta" && event.delta?.type === "input_json_delta") {
        const piece = event.delta.partial_json ?? "";
        const block = writing.get(event.index);
        if (block) {
          block.call.text += piece;
          block.scanner.add(piece);
        }
      }
      if (event.type === "content_block_stop") writing.delete(event.index);
      if (event.type === "content_block_start" && event.content_block?.type === "text" && wroteText) {
        send({ type: "text", delta: "\n\n" });
      }
      if (event.type === "content_block_delta" && event.delta?.type === "thinking_delta" && event.delta.thinking) {
        send({ type: "thought", delta: event.delta.thinking });
      }
      if (event.type === "content_block_delta" && event.delta?.type === "text_delta") {
        wroteText = true;
        send({ type: "text", delta: event.delta.text });
      }
    } else if (message.type === "user" && Array.isArray(message.message?.content)) {
      // Answers to calls. One the app was never asked about was refused on the way.
      for (const part of message.message.content) {
        if (part?.type !== "tool_result") continue;
        const at = written.findIndex((call) => call.useId === part.tool_use_id);
        if (at >= 0) {
          written.splice(at, 1);
          send({ type: "tool_abandoned", useId: part.tool_use_id });
        }
      }
    } else if (message.type === "result") {
      wroteText = false;
      written.length = 0;
      if (message.modelUsage && typeof message.modelUsage === "object") {
        let matched = null;
        let largest = 0;
        for (const [modelName, stats] of Object.entries(message.modelUsage)) {
          const cw = Number(stats?.contextWindow);
          if (!Number.isFinite(cw) || cw <= 0) continue;
          const rounded = Math.round(cw);
          if (primaryModel && (modelName === primaryModel || modelName.startsWith(primaryModel))) {
            matched = rounded;
            break;
          }
          if (rounded > largest) largest = rounded;
        }
        const resolved = matched ?? (largest > 0 ? largest : null);
        if (resolved) knownContextWindow = resolved;
        const used = lastInputTokens + lastOutputTokens;
        if (used > 0 && knownContextWindow > 0) {
          const payload = { type: "usage", used, input: lastInputTokens, output: lastOutputTokens, limit: knownContextWindow };
          if (lastCachedTokens > 0) payload.cached = lastCachedTokens;
          send(payload);
        }
      }
      if (message.subtype === "success" && !message.is_error) {
        send({ type: "done" });
      } else {
        const detail = message.errors?.join("\n") || message.result || message.subtype;
        send({ type: "error", message: String(detail) });
        send({ type: "done" });
      }
    }
  }
}

let started = false;
const lines = createInterface({ input: process.stdin });
lines.on("line", (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }
  switch (message.type) {
    case "start":
      // One conversation a program: a second start would run a second query beside it.
      if (started) break;
      started = true;
      run(message).then(
        () => exit(0),
        (error) => {
          send({ type: "error", message: String(error?.message ?? error) });
          send({ type: "done" });
          exit(1);
        },
      );
      break;
    case "user": {
      // Pictures the person attached follow the text, each after a line saying what it is.
      const images = message.images ?? [];
      if (images.length === 0) {
        pending.push(message.text);
      } else {
        const content = [{ type: "text", text: message.text }];
        for (const image of images) {
          if (image.label) content.push({ type: "text", text: image.label });
          content.push({
            type: "image",
            source: { type: "base64", media_type: image.mediaType ?? "image/jpeg", data: image.data },
          });
        }
        pending.push(content);
      }
      wake?.();
      break;
    }
    case "effort":
      // Applies from the next message of the conversation in progress.
      conversation?.applyFlagSettings({ effortLevel: message.effort ?? null }).catch(() => {});
      break;
    case "fast":
      // Applies from the next message of the conversation in progress.
      saidFast = "";
      conversation?.applyFlagSettings({ fastMode: Boolean(message.on) }).catch(() => {});
      break;
    case "tool_result":
      waiting.get(message.id)?.(message);
      waiting.delete(message.id);
      break;
    case "interrupt":
      // Answer anything the model is waiting on so the turn can end.
      for (const [id, resolve] of waiting) resolve({ id, text: "Stopped by the user.", isError: true });
      waiting.clear();
      conversation?.interrupt().catch(() => {});
      break;
  }
});
// Ending, for whatever reason, ends the Claude program the SDK started too, rather than
// leaving it running with no one to talk to.
function shutDown(code) {
  closed = true;
  wake?.();
  try {
    conversation?.close();
  } catch {}
  exit(code);
}
lines.on("close", () => shutDown(0));
process.on("SIGTERM", () => shutDown(0));
process.on("SIGHUP", () => shutDown(0));
