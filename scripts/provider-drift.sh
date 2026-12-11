#!/usr/bin/env bash
# Check that the installed Codex still speaks the app-server protocol Tango's CodexTransport uses.
# Usage: ./scripts/provider-drift.sh [--write-projection] [--projection <path>] [--codex-schema <dir>] | --self-test
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECTION="$ROOT/scripts/codex-schema-projection.json"
SCHEMA_DIR=""
MODE="check"
SELF_TEST=0

while [ $# -gt 0 ]; do
    case "$1" in
        --write-projection) MODE="write" ;;
        --projection) PROJECTION="${2:?--projection needs a path}"; shift ;;
        --codex-schema) SCHEMA_DIR="${2:?--codex-schema needs a dir}"; shift ;;
        --self-test) SELF_TEST=1 ;;
        -h|--help) sed -n '2,3s/^# //p' "$0"; exit 0 ;;
        *) echo "Unknown flag: $1" >&2; exit 2 ;;
    esac
    shift
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/tango-provider-drift.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# Every codex call goes through here. The whole process group is ended on a timeout: an npm install
# of codex is a wrapper, and the program it started would otherwise hold our pipe open.
codex_within_30s() {
    python3 -c '
import os, signal, subprocess, sys
process = subprocess.Popen(["codex"] + sys.argv[1:], stdin=subprocess.DEVNULL, start_new_session=True)
command = "codex " + " ".join(sys.argv[1:])
try:
    if process.wait(timeout=30) != 0:
        sys.exit(f"Error: {command} failed (exit {process.returncode}).")
except subprocess.TimeoutExpired:
    sys.exit(f"Error: {command} timed out after 30s.")
finally:
    if process.returncode is None:
        os.killpg(process.pid, signal.SIGKILL)
' "$@"
}

print_versions() {
    python3 - "$ROOT" "$PROJECTION" "$1" <<'PY'
import json, os, re, shutil, subprocess, sys

root, projection, codex_local = sys.argv[1:]

def output(*command):
    """Informational only, so a program that is missing, fails or is slow is shown as n/a."""
    try:
        return subprocess.check_output(command, stderr=subprocess.DEVNULL, text=True, timeout=15).strip() or "n/a"
    except (OSError, subprocess.SubprocessError):
        return "n/a"

with open(os.path.join(root, "Sources/PaperEditor/Assistant/package.json")) as file:
    sdk = json.load(file)["dependencies"]["@anthropic-ai/claude-agent-sdk"]
schema = "n/a"
if os.path.exists(projection):
    with open(projection) as file:
        schema = json.load(file).get("codexVersion", "n/a")
with open(os.path.join(root, "docs/editor-and-assistant.md"), encoding="utf-8") as file:
    agy = re.search(r"Tried against agy ([0-9][0-9A-Za-z._-]*)", file.read())

print("Provider versions (informational):")
for row in [
    ("Package", "Baseline", "Local", "Upstream"),
    ("@anthropic-ai/claude-agent-sdk", sdk, "n/a (bundled on demand)", output("npm", "view", "@anthropic-ai/claude-agent-sdk", "version")),
    ("@openai/codex", schema, codex_local, output("npm", "view", "@openai/codex", "version")),
    ("Antigravity CLI (agy)", agy.group(1) if agy else "n/a", output("agy", "--version") if shutil.which("agy") else "not installed", "n/a (CLI only)"),
]:
    print("  {:<32} {:<22} {:<24} {}".format(*row))
print()
PY
}

# schema_tool check|write <schema dir> <projection> <codex version>
# schema_tool fixture <schema dir> <change>
schema_tool() {
    python3 - "$@" <<'PY'
import json, os, re, sys

# What CodexTransport.swift sends, as sample params. A key ending in "?" is sometimes left out.
INPUT = [{"type": "text", "text": "Hi"}, {"type": "localImage", "path": "/tmp/picture-1.jpg"}]
TOOL = {"type": "function", "name": "undo", "description": "Undo", "inputSchema": {"type": "object"}}
CLIENT_REQUESTS = {
    "initialize": {"clientInfo": {"name": "tango", "title": "Tango", "version": "0.1"}, "capabilities": {"experimentalApi": True}},
    "account/read": {},
    "model/list": {"cursor?": "next"},
    # Not sent by the app: docs/editor-and-assistant.md reads the MCP settings back with it by hand.
    "config/read": {},
    "thread/start": {
        "cwd": "/tmp/chat", "approvalPolicy": "never", "sandbox": "read-only", "ephemeral": True,
        "baseInstructions": "Help", "dynamicTools": [TOOL], "model?": "gpt", "serviceTier?": "priority",
    },
    "turn/start": {"threadId": "t", "input": INPUT, "summary": "auto", "serviceTier": "default", "effort?": "high"},
    "turn/steer": {"threadId": "t", "expectedTurnId": "u", "input": INPUT},
    "turn/interrupt": {"threadId": "t", "turnId": "u"},
}
CLIENT_NOTIFICATIONS = {"initialized": {}}

# How it answers what Codex asks: the schema of the answer, and the answer.
DENIED = {"decision": {"denied": {"rejection": "No"}}}
ANSWERS = {
    "item/tool/call": ("DynamicToolCallResponse.json", {
        "contentItems": [{"type": "inputText", "text": "Done"}, {"type": "inputImage", "imageUrl": "data:image/jpeg;base64,"}],
        "success": True,
    }),
    "item/commandExecution/requestApproval": ("CommandExecutionRequestApprovalResponse.json", {"decision": "decline"}),
    "item/fileChange/requestApproval": ("FileChangeRequestApprovalResponse.json", {"decision": "decline"}),
    "execCommandApproval": ("ExecCommandApprovalResponse.json", DENIED),
    "applyPatchApproval": ("ApplyPatchApprovalResponse.json", DENIED),
    "item/permissions/requestApproval": ("PermissionsRequestApprovalResponse.json", {"permissions": {}, "scope": "turn"}),
    "mcpServer/elicitation/request": ("McpServerElicitationRequestResponse.json", {"action": "decline"}),
    "item/tool/requestUserInput": ("ToolRequestUserInputResponse.json", {"answers": {}}),
}

# What it reads: a.b is a field, a[] each item, a<x> the case of a union whose type is x, and a=x a
# value it looks for. Keys it only falls back to when one of these is missing are left out.
SERVER_NOTIFICATIONS = {
    "turn/started": "threadId turn.id",
    "item/started": "threadId item<dynamicToolCall>.id item<dynamicToolCall>.tool item<reasoning>.id",
    "item/agentMessage/delta": "threadId itemId delta",
    "item/reasoning/summaryTextDelta": "threadId itemId delta",
    "item/reasoning/textDelta": "threadId itemId delta",
    "item/reasoning/summaryPartAdded": "threadId summaryIndex",
    "error": "threadId willRetry error.message",
    "thread/tokenUsage/updated": "threadId tokenUsage.last.inputTokens tokenUsage.last.outputTokens "
        "tokenUsage.last.cachedInputTokens tokenUsage.last.totalTokens tokenUsage.modelContextWindow",
    "turn/completed": "threadId turn.id turn.status=failed turn.error.message",
}
SERVER_REQUESTS = {"item/tool/call": "threadId callId tool arguments"}
RESPONSES = {
    "account/read": ("v2/GetAccountResponse.json", "requiresOpenaiAuth account.type=chatgpt account.type=apiKey"),
    "model/list": ("v2/ModelListResponse.json", "nextCursor data[].id data[].defaultReasoningEffort "
        "data[].supportedReasoningEfforts[].reasoningEffort data[].serviceTiers[].id data[].serviceTiers[].name data[].additionalSpeedTiers[]"),
    "thread/start": ("v2/ThreadStartResponse.json", "thread.id model reasoningEffort"),
    "turn/start": ("v2/TurnStartResponse.json", "turn.id"),
}

STEP = re.compile(r"(\w+)(?:<(\w+)>)?(\[\])?")
JSON_TYPES = {dict: "object", list: "array", str: "string", bool: "boolean"}


def listed(value):
    return value if isinstance(value, list) else [value]


def values(node):
    """The only values a node allows, or None when it does not say."""
    return [node["const"]] if "const" in node else node.get("enum")


def alternatives(doc, node):
    """The plain schemas a node stands for, with its references and unions followed."""
    if node is True:
        return [{}]
    if "$ref" in node:
        return alternatives(doc, doc["definitions"][node["$ref"].split("/")[-1]])
    members = [member for union in ("anyOf", "oneOf", "allOf") for member in node.get(union, [])]
    found = [plain for member in members for plain in alternatives(doc, member)]
    return found if members and "properties" not in node else found + [node]


def refusal(doc, node, value, path):
    """Why a schema does not take a value Tango sends, or None. A field it does not name is refused."""
    if node is False:
        return f"{path} is gone"
    cases = alternatives(doc, node)
    if isinstance(value, dict) and "type" in value:
        same = [plain for plain in cases if value["type"] in (values(plain.get("properties", {}).get("type", {})) or [])]
        cases = same or cases
    reasons = []
    for plain in cases:
        reason = plain_refusal(doc, plain, value, path)
        if reason is None:
            return None
        reasons.append(reason)
    # The case that matched furthest says most: its reason names the deepest field.
    return max(reasons, key=lambda reason: reason.split(" ")[0].count("."))


def plain_refusal(doc, node, value, path):
    allowed = values(node)
    if allowed is not None and value not in allowed:
        return f"{path} no longer takes {value!r}"
    if "type" in node and JSON_TYPES[type(value)] not in listed(node["type"]):
        return f"{path} no longer takes a value of type {JSON_TYPES[type(value)]}"
    if isinstance(value, dict):
        missing = [name for name in node.get("required", []) if name not in value]
        if missing:
            return f"{path}.{missing[0]} is now required"
        others = node.get("additionalProperties", "properties" not in node)
        fields = [(node.get("properties", {}).get(name, others), item, f"{path}.{name}") for name, item in value.items()]
    elif isinstance(value, list):
        fields = [(node.get("items", True), item, f"{path}[]") for item in value]
    else:
        fields = []
    return next(filter(None, (refusal(doc, *field) for field in fields)), None)


def types_read(doc, node, path):
    """The types a field Tango reads can have, with "optional" when it can be left out; none when it is gone."""
    path, _, wanted = path.partition("=")
    nodes, optional = alternatives(doc, node), set()
    for step in path.split("."):
        name, case, each = STEP.fullmatch(step).groups()
        holders = [plain for plain in nodes if name in plain.get("properties", {})]
        if len(holders) < len(nodes) or any(name not in plain.get("required", []) for plain in holders):
            optional = {"optional"}
        nodes = [plain for holder in holders for plain in alternatives(doc, holder["properties"][name])]
        if case:
            nodes = [plain for plain in nodes if case in (values(plain.get("properties", {}).get("type", {})) or [])]
        if each:
            if any(listed(plain.get("type")) != ["array"] for plain in nodes):
                optional = {"optional"}
            nodes = [item for plain in nodes if "items" in plain for item in alternatives(doc, plain["items"])]
    if wanted:
        nodes = [plain for plain in nodes if wanted in (values(plain) or [])]
    return {kind for plain in nodes for kind in listed(plain.get("type", "any"))} | optional if nodes else set()


def inspect(schema_dir):
    """The projection of a schema, and what in it Tango could not work with."""
    problems = []

    def load(name):
        with open(os.path.join(schema_dir, name)) as file:
            return json.load(file)

    def methods(name):
        doc = load(name)
        return doc, {method: entry for entry in doc["oneOf"] for method in values(entry["properties"]["method"])}

    def read(label, doc, node, paths):
        found = {path: types_read(doc, node, path) for path in paths.split()}
        problems.extend(f"{label}: {path} is gone" for path, types in found.items() if not types)
        return {path: "|".join(sorted(types)) for path, types in found.items()}

    for name, sent in (("ClientRequest.json", CLIENT_REQUESTS), ("ClientNotification.json", CLIENT_NOTIFICATIONS)):
        doc, entries = methods(name)
        for method, sample in sent.items():
            if method not in entries:
                problems.append(f"{method}: the method is gone")
                continue
            params = entries[method]["properties"].get("params", not sample)
            full = {key.rstrip("?"): value for key, value in sample.items()}
            least = {key: value for key, value in sample.items() if not key.endswith("?")}
            reason = refusal(doc, params, full, "params") or refusal(doc, params, least, "params")
            if reason:
                problems.append(f"{method}: {reason}")

    received = {}
    server_requests, asked = methods("ServerRequest.json")
    notifications, notified = methods("ServerNotification.json")
    for doc, entries, reads in ((notifications, notified, SERVER_NOTIFICATIONS), (server_requests, asked, SERVER_REQUESTS)):
        for method, paths in reads.items():
            if method in entries:
                received[method] = read(method, doc, entries[method]["properties"].get("params", {}), paths)
            else:
                problems.append(f"{method}: the method is gone")
    for method, (name, answer) in ANSWERS.items():
        if method not in asked and method not in SERVER_REQUESTS:
            problems.append(f"{method}: the method is gone")
        elif method in asked:
            doc = load(name)
            reason = refusal(doc, doc, answer, "answer")
            if reason:
                problems.append(f"{method}: {reason}")
    responses = {}
    for method, (name, paths) in RESPONSES.items():
        doc = load(name)
        responses[method] = read(f"{method} response", doc, doc, paths)
    return {"allServerRequestMethods": sorted(asked), "received": received, "responses": responses}, problems


def drift(baseline, current):
    """What changed since the baseline. Fewer types than before is safe to read; more is not."""
    before, now = set(baseline["allServerRequestMethods"]), set(current["allServerRequestMethods"])
    changes = [f"allServerRequestMethods: {method} was added" for method in sorted(now - before)]
    changes += [f"allServerRequestMethods: {method} was removed" for method in sorted(before - now)]
    for section in ("received", "responses"):
        for method, fields in current[section].items():
            for path, types in fields.items():
                old = baseline[section].get(method, {}).get(path)
                if old is None:
                    changes.append(f"{method}: {path} is not in the baseline; run --write-projection")
                    continue
                new = set(types.split("|")) - set(old.split("|"))
                if types and new and not ("any" in old.split("|") and "optional" not in new):
                    changes.append(f"{method}: {path} was {old}, is now {types}")
    return changes


def write_fixture(schema_dir, change):
    """Writes a small made-up schema with all that Tango uses, and one change made to it."""
    def schema_of(value):
        node = {"type": JSON_TYPES[type(value)]}
        if isinstance(value, dict) and value:
            node["properties"] = {key.rstrip("?"): schema_of(item) for key, item in value.items()}
            node["required"] = [key for key in value if not key.endswith("?")]
        elif isinstance(value, list):
            node["items"] = {"oneOf": [schema_of(item) for item in value]}
        return node

    def schema_read(paths):
        root = {"type": "object", "properties": {}, "required": []}
        for path in paths.split():
            path, _, wanted = path.partition("=")
            node = root
            for step in path.split("."):
                name, case, each = STEP.fullmatch(step).groups()
                node.setdefault("type", "object")
                if name not in node.setdefault("properties", {}):
                    node["properties"][name] = {}
                    node.setdefault("required", []).append(name)
                node = node["properties"][name]
                if case:
                    cases = node.setdefault("oneOf", [])
                    tagged = next((one for one in cases if one["properties"]["type"]["enum"] == [case]), None)
                    if tagged is None:
                        tagged = {"type": "object", "properties": {"type": {"type": "string", "enum": [case]}}, "required": ["type"]}
                        cases.append(tagged)
                    node = tagged
                if each:
                    node["type"] = "array"
                    node = node.setdefault("items", {})
            node["type"] = "string"
            if wanted:
                node.setdefault("enum", []).append(wanted)
        return root

    def envelope(payloads):
        names = {method: re.sub(r"\W", "_", method) for method in payloads}
        return {
            "definitions": {names[method]: params for method, params in payloads.items()},
            "oneOf": [{"properties": {"method": {"enum": [method]}, "params": {"$ref": f"#/definitions/{name}"}}} for method, name in names.items()],
        }

    requests = {method: schema_of(sample) for method, sample in CLIENT_REQUESTS.items()}
    notifications = {method: schema_read(paths) for method, paths in SERVER_NOTIFICATIONS.items()}
    asked = {method: schema_read(SERVER_REQUESTS.get(method, "")) for method in ANSWERS}
    usage = notifications["thread/tokenUsage/updated"]["properties"]["tokenUsage"]["properties"]["last"]
    if change == "remove-method":
        del notifications["thread/tokenUsage/updated"]
    elif change == "remove-field":
        del usage["properties"]["totalTokens"]
    elif change == "change-type":
        usage["properties"]["totalTokens"]["type"] = "object"
    elif change == "remove-sent-field":
        del requests["thread/start"]["properties"]["dynamicTools"]
        requests["thread/start"]["required"].remove("dynamicTools")
    elif change == "require-param":
        requests["turn/start"]["required"].append("region")
    elif change == "add-server-request":
        asked["item/new/request"] = {"type": "object"}
    elif change == "add-optional-field":
        for node in (usage, requests["turn/start"], asked["item/tool/call"]):
            node["properties"]["unrelated"] = {"type": ["string", "null"]}
    elif change != "none":
        sys.exit(f"Unknown fixture change: {change}")

    files = {
        "ClientRequest.json": envelope(requests),
        "ClientNotification.json": envelope({method: {} for method in CLIENT_NOTIFICATIONS}),
        "ServerNotification.json": envelope(notifications),
        "ServerRequest.json": envelope(asked),
    }
    files.update({name: schema_of(answer) for name, answer in ANSWERS.values()})
    files.update({name: schema_read(paths) for name, paths in RESPONSES.values()})
    os.makedirs(os.path.join(schema_dir, "v2"))
    for name, doc in files.items():
        with open(os.path.join(schema_dir, name), "w") as file:
            json.dump(doc, file)


mode, schema_dir = sys.argv[1:3]
if mode == "fixture":
    write_fixture(schema_dir, sys.argv[3])
    sys.exit()

projection_path, version = sys.argv[3:]
try:
    current, problems = inspect(schema_dir)
    if mode == "check":
        with open(projection_path) as file:
            baseline = json.load(file)
        problems += drift(baseline, current)
except FileNotFoundError as error:
    sys.exit(f"Error: {error.filename} is missing.")
if problems:
    print("Codex schema drift:", *problems, sep="\n  ", file=sys.stderr)
    sys.exit(1)
if mode == "write":
    with open(projection_path, "w") as file:
        json.dump({"codexVersion": version, **current}, file, indent=2, sort_keys=True)
        file.write("\n")
    print(f"Wrote {projection_path} from {version}")
else:
    print(f"Codex schema: OK ({version}, against the baseline from {baseline['codexVersion']})")
PY
}

# Runs this script on a made-up schema with one change, and wants it to pass, or to fail naming `expected`.
expect() {
    local change="$1" expected="$2" status=0
    schema_tool fixture "$TMP/$change" "$change"
    "$0" --codex-schema "$TMP/$change" --projection "$TMP/baseline.json" >"$TMP/output" 2>&1 || status=$?
    if { [ "$expected" = pass ] && [ "$status" -eq 0 ]; } ||
        { [ "$expected" != pass ] && [ "$status" -eq 1 ] && grep -qF "$expected" "$TMP/output"; }; then
        echo "ok: $change (exit $status)"
    else
        echo "FAILED: $change (exit $status, expected: $expected)" >&2
        cat "$TMP/output" >&2
        exit 1
    fi
}

if [ "$SELF_TEST" -eq 1 ]; then
    schema_tool fixture "$TMP/baseline" none
    "$0" --codex-schema "$TMP/baseline" --projection "$TMP/baseline.json" --write-projection >/dev/null
    expect none pass
    expect remove-method "thread/tokenUsage/updated: the method is gone"
    expect remove-field "thread/tokenUsage/updated: tokenUsage.last.totalTokens is gone"
    expect change-type "tokenUsage.last.totalTokens was string, is now object"
    expect remove-sent-field "thread/start: params.dynamicTools is gone"
    expect require-param "turn/start: params.region is now required"
    expect add-server-request "allServerRequestMethods: item/new/request was added"
    expect add-optional-field pass
    echo "Self-test: OK"
    exit 0
fi

if [ -n "$SCHEMA_DIR" ]; then
    schema_tool "$MODE" "$SCHEMA_DIR" "$PROJECTION" "supplied schema"
elif command -v codex >/dev/null 2>&1; then
    VERSION="$(codex_within_30s --version)"
    print_versions "$VERSION"
    # --experimental includes dynamicTools, which Tango's tools are given as.
    codex_within_30s app-server generate-json-schema --experimental --out "$TMP/schema" >/dev/null
    schema_tool "$MODE" "$TMP/schema" "$PROJECTION" "$VERSION"
elif [ "$MODE" = write ]; then
    echo "Error: --write-projection needs the codex CLI or --codex-schema." >&2
    exit 1
else
    print_versions "not installed"
    echo "Codex schema: skipped, nothing was checked (codex is not installed and no --codex-schema was given)"
fi
