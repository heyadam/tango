#!/usr/bin/env bash
# Detect upstream provider drift against Tango's checked-in baselines without CI AI tokens.
# Usage: ./scripts/provider-drift.sh [--models] [--dump-models] [--projection <path>] [--codex-schema <dir>] [--write-projection]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECTION="$ROOT/scripts/codex-schema-projection.json"
CODEX_SCHEMA_DIR=""
CHECK_MODELS=0
DUMP_MODELS=0
WRITE_PROJECTION=0

while [ $# -gt 0 ]; do
    case "$1" in
        --models) CHECK_MODELS=1 ;;
        --dump-models) DUMP_MODELS=1 ;;
        --write-projection) WRITE_PROJECTION=1 ;;
        --projection) PROJECTION="${2:?--projection needs a path}"; shift ;;
        --codex-schema) CODEX_SCHEMA_DIR="${2:?--codex-schema needs a dir}"; shift ;;
        -h|--help)
            sed -n '2,3p' "$0" | sed 's/^# //'
            exit 0
            ;;
        *) echo "Unknown flag: $1" >&2; exit 2 ;;
    esac
    shift
done

STATUS=0
TMP_SCHEMA=""
trap '[ -n "$TMP_SCHEMA" ] && rm -rf "$TMP_SCHEMA"' EXIT

# 1. Informational version summary (baseline vs local binary vs npm registry)
python3 - "$ROOT" "$PROJECTION" <<'PY'
import json, os, re, shutil, subprocess, sys

root, proj_path = sys.argv[1:3]

def read_json(path):
    with open(path) as f:
        return json.load(f)

def cmd_out(args, timeout=15):
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, text=True, timeout=timeout).strip() or "n/a"
    except Exception:
        return "n/a"

def npm_latest(pkg):
    return cmd_out(["npm", "view", pkg, "version"]) if shutil.which("npm") else "n/a"

pkg = read_json(os.path.join(root, "Sources/PaperEditor/Assistant/package.json"))
sdk_pinned = pkg.get("dependencies", {}).get("@anthropic-ai/claude-agent-sdk", "unknown")

codex_schema_ver = read_json(proj_path).get("codexVersion", "n/a") if os.path.exists(proj_path) else "n/a"

docs_text = open(os.path.join(root, "docs/editor-and-assistant.md")).read()
agy_match = re.search(r"Tried against agy ([0-9][0-9A-Za-z._-]*)", docs_text)
agy_baseline = agy_match.group(1) if agy_match else "unknown"

codex_local = cmd_out(["codex", "--version"]) if shutil.which("codex") else "not installed"
agy_local = cmd_out(["agy", "--version"]) if shutil.which("agy") else "not installed"

rows = [
    ("@anthropic-ai/claude-agent-sdk", f"pkg:{sdk_pinned}", "n/a (bundled on demand)", npm_latest("@anthropic-ai/claude-agent-sdk")),
    ("@openai/codex", f"schema:{codex_schema_ver}", codex_local, npm_latest("@openai/codex")),
    ("Antigravity CLI (agy)", f"docs:{agy_baseline}", agy_local, "n/a (CLI-only)"),
]

print("Provider versions (informational):")
print(f"  {'Package':<32} {'Baseline':<22} {'Local':<24} {'Upstream'}")
for name, base, local, up in rows:
    print(f"  {name:<32} {base:<22} {local:<24} {up}")
PY

# 2. Codex app-server schema projection diff (using --experimental to include dynamicTools)
if [ -z "$CODEX_SCHEMA_DIR" ] && command -v codex >/dev/null 2>&1; then
    TMP_SCHEMA="$(mktemp -d "${TMPDIR:-/tmp}/tango-codex-schema.XXXXXX")"
    if ! python3 - "$TMP_SCHEMA" <<'PY'
import subprocess, sys
try:
    subprocess.run(
        ["codex", "app-server", "generate-json-schema", "--experimental", "--out", sys.argv[1]],
        stdout=subprocess.DEVNULL,
        timeout=30,
        check=True,
    )
except subprocess.TimeoutExpired:
    print("Error: codex app-server generate-json-schema timed out after 30s.", file=sys.stderr)
    sys.exit(1)
except subprocess.CalledProcessError as exc:
    print(
        f"Error: codex app-server generate-json-schema --experimental failed (exit {exc.returncode}; upgrade codex or pass --codex-schema).",
        file=sys.stderr,
    )
    sys.exit(1)
PY
    then
        exit 1
    fi
    CODEX_SCHEMA_DIR="$TMP_SCHEMA"
fi

if [ -n "$CODEX_SCHEMA_DIR" ]; then
    CODEX_VER="$(codex --version 2>/dev/null || echo 'unknown')"
    MODE="check"
    [ "$WRITE_PROJECTION" -eq 1 ] && MODE="write"
    if ! python3 - "$CODEX_SCHEMA_DIR" "$CODEX_VER" "$PROJECTION" "$MODE" <<'PY'
import difflib, json, os, sys

schema_dir, codex_ver, proj_path, mode = sys.argv[1:5]

required_files = [
    "ClientRequest.json",
    "ServerNotification.json",
    "ServerRequest.json",
    "v2/GetAccountResponse.json",
    "v2/ModelListResponse.json",
    "v2/ThreadStartResponse.json",
    "v2/TurnStartResponse.json",
]
for rel in required_files:
    p = os.path.join(schema_dir, rel)
    if not os.path.exists(p):
        print(f"Missing required Codex schema file: {p}", file=sys.stderr)
        sys.exit(1)

def load(rel):
    return json.load(open(os.path.join(schema_dir, rel)))

def resolve_ref(doc, obj):
    seen = set()
    while isinstance(obj, dict) and "$ref" in obj:
        ref = obj["$ref"]
        if ref in seen or not ref.startswith("#/definitions/"):
            break
        seen.add(ref)
        obj = doc.get("definitions", {}).get(ref.split("#/definitions/", 1)[1], {})
    return obj

def method_map(doc):
    out = {}
    for entry in doc.get("oneOf", []):
        m = entry.get("properties", {}).get("method", {}).get("enum", [])
        if len(m) == 1:
            out[m[0]] = entry
    return out

def params_keys(doc, entry):
    p = resolve_ref(doc, entry.get("properties", {}).get("params", {}))
    keys = set(p.get("properties", {}).keys())
    for union_key in ("oneOf", "anyOf", "allOf"):
        for sub in p.get(union_key, []):
            sub_resolved = resolve_ref(doc, sub)
            keys.update(sub_resolved.get("properties", {}).keys())
    return sorted(keys)

cr = load("ClientRequest.json")
sn = load("ServerNotification.json")
sr = load("ServerRequest.json")
cr_m, sn_m, sr_m = method_map(cr), method_map(sn), method_map(sr)

wanted_requests = [
    "initialize", "account/read", "model/list", "thread/start",
    "turn/start", "turn/steer", "turn/interrupt",
]
wanted_notifications = [
    "turn/started", "item/started",
    "item/agentMessage/delta", "item/reasoning/summaryTextDelta",
    "item/reasoning/summaryPartAdded", "item/reasoning/textDelta",
    "error", "turn/completed",
]
wanted_server_requests = [
    "item/tool/call", "item/commandExecution/requestApproval",
    "item/fileChange/requestApproval", "item/permissions/requestApproval",
    "applyPatchApproval", "execCommandApproval",
    "mcpServer/elicitation/request", "item/tool/requestUserInput",
]
resp_files = {
    "account/read": "v2/GetAccountResponse.json",
    "model/list": "v2/ModelListResponse.json",
    "thread/start": "v2/ThreadStartResponse.json",
    "turn/start": "v2/TurnStartResponse.json",
}

model_list = load(resp_files["model/list"])
acct_resp = load(resp_files["account/read"])

def build_projection(version_label):
    return {
        "codexVersion": version_label,
        "clientRequests": {m: params_keys(cr, cr_m[m]) if m in cr_m else None for m in wanted_requests},
        "serverNotifications": {m: params_keys(sn, sn_m[m]) if m in sn_m else None for m in wanted_notifications},
        "serverRequests": {m: params_keys(sr, sr_m[m]) if m in sr_m else None for m in wanted_server_requests},
        "allServerRequestMethods": sorted(sr_m.keys()),
        "responses": {k: sorted(load(v).get("properties", {}).keys()) for k, v in resp_files.items()},
        "modelObjectKeys": sorted(model_list.get("definitions", {}).get("Model", {}).get("properties", {}).keys()),
        "turnObjectKeys": sorted(load(resp_files["turn/start"]).get("definitions", {}).get("Turn", {}).get("properties", {}).keys()),
        "accountObjectCases": sorted(
            sub.get("title", sub.get("type", "")) + ":" + ",".join(sorted(sub.get("properties", {}).keys()))
            for sub in acct_resp.get("definitions", {}).get("Account", {}).get("oneOf", acct_resp.get("definitions", {}).get("Account", {}).get("anyOf", []))
            if isinstance(sub, dict)
        ),
    }

if mode == "write":
    projection = build_projection(codex_ver)
    with open(proj_path, "w") as f:
        json.dump(projection, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"\nWrote {proj_path} from {codex_ver}")
else:
    if not os.path.exists(proj_path):
        print(f"Missing baseline projection: {proj_path}", file=sys.stderr)
        sys.exit(1)
    baseline = json.load(open(proj_path))
    current = build_projection(baseline.get("codexVersion", codex_ver))
    if baseline != current:
        a = json.dumps(baseline, indent=2, sort_keys=True).splitlines()
        b = json.dumps(current, indent=2, sort_keys=True).splitlines()
        print("\nCodex schema projection drift detected:", file=sys.stderr)
        for line in difflib.unified_diff(a, b, fromfile="baseline", tofile="current", lineterm=""):
            print(line, file=sys.stderr)
        sys.exit(1)
    print(f"\nCodex schema projection: OK ({codex_ver}; projection unchanged since {baseline.get('codexVersion', 'unknown')} in {os.path.basename(proj_path)})")
PY
    then
        STATUS=1
    fi
elif [ "$WRITE_PROJECTION" -eq 1 ]; then
    echo "Error: cannot write projection because codex CLI is not installed and no --codex-schema was supplied." >&2
    exit 1
else
    echo ""
    echo "Codex schema projection: skipped (codex CLI not installed and no --codex-schema given)"
fi

# 3. Shipped model catalog extraction & optional live /models check
if [ "$CHECK_MODELS" -eq 1 ] || [ "$DUMP_MODELS" -eq 1 ]; then
    if ! python3 - "$ROOT" "$CHECK_MODELS" "$DUMP_MODELS" <<'PY'
import json, os, re, sys, urllib.parse, urllib.request

root = sys.argv[1]
check_live = sys.argv[2] == "1"
dump_only = sys.argv[3] == "1"

ai_text = open(os.path.join(root, "Sources/PaperEngine/AI.swift")).read()
prov_text = open(os.path.join(root, "Sources/PaperEditor/AssistantProvider.swift")).read()

# Resolve string constants (e.g. claudeOpus = "claude-opus-5-5") before parsing array expressions.
consts = {
    name: val
    for name, val in re.findall(r'\bstatic\s+let\s+(\w+)\s*=\s*"([^"]+)"', ai_text + "\n" + prov_text)
}

def strip_line_comments(text):
    out, i, n = [], 0, len(text)
    in_str = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
        elif ch == '"':
            in_str = True
            out.append(ch)
            i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)

def scan_balanced_array(text, var_name):
    cleaned = strip_line_comments(text)
    m = re.search(rf'\b{var_name}\b(?:\s*:\s*[^=\n]+)?\s*=\s*\[', cleaned)
    if not m:
        raise ValueError(f"Could not locate array declaration for {var_name}")
    i, n = m.end(), len(cleaned)
    depth, in_str = 1, False
    start = i
    while i < n and depth > 0:
        ch = cleaned[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_str = False
        elif ch == '"':
            in_str = True
        elif ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                return cleaned[start:i]
        i += 1
    raise ValueError(f"Unterminated array literal for {var_name}")

def split_top_level_commas(body):
    parts, cur, depth, in_str = [], [], 0, False
    i, n = 0, len(body)
    while i < n:
        ch = body[i]
        if in_str:
            cur.append(ch)
            if ch == "\\" and i + 1 < n:
                cur.append(body[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
        elif ch == '"':
            in_str = True
            cur.append(ch)
        elif ch in "([{":
            depth += 1
            cur.append(ch)
        elif ch in ")]}":
            depth = max(0, depth - 1)
            cur.append(ch)
        elif ch == "," and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
        i += 1
    if cur:
        parts.append("".join(cur))
    return parts

def resolve_array(text, var_name):
    body = scan_balanced_array(text, var_name)
    out = []
    for raw in split_top_level_commas(body):
        tok = raw.strip()
        if not tok:
            continue
        lit = re.match(r'^"([^"]+)"$', tok)
        if lit:
            out.append(lit.group(1))
            continue
        if re.match(r'^(?:\w+\.)?\w+$', tok):
            ident = tok.split(".")[-1]
            if ident in consts:
                out.append(consts[ident])
                continue
        raise ValueError(f"Unresolved array token in {var_name}: {tok!r}")
    return out

def dedup(items):
    seen, out = set(), []
    for item in items:
        if item not in seen:
            seen.add(item)
            out.append(item)
    return out

try:
    m_fable = re.search(r'\bfable\s*=\s*Model\(\.claude,\s*"([^"]+)"\)', prov_text)
    extra_claude = [consts["fable"]] if "fable" in consts else ([m_fable.group(1)] if m_fable else [])
    anthropic_ids = dedup(resolve_array(ai_text, "claudeTextModels") + extra_claude)
    openai_ids = dedup(resolve_array(ai_text, "openAITextModels"))
    gemini_ids = dedup(resolve_array(prov_text, "gemini"))
except ValueError as exc:
    print(f"Error extracting shipped model IDs: {exc}", file=sys.stderr)
    sys.exit(1)

shipped_by_provider = [
    ("OpenAI", os.environ.get("OPENAI_API_KEY"), "https://api.openai.com/v1/models", lambda k: {"Authorization": f"Bearer {k}"}, openai_ids),
    ("Anthropic", os.environ.get("ANTHROPIC_API_KEY"), "https://api.anthropic.com/v1/models?limit=1000", lambda k: {"x-api-key": k, "anthropic-version": "2023-06-01"}, anthropic_ids),
    ("Gemini", os.environ.get("GEMINI_API_KEY"), "https://generativelanguage.googleapis.com/v1beta/openai/models", lambda k: {"Authorization": f"Bearer {k}"}, gemini_ids),
]

for label, _, _, _, ids in shipped_by_provider:
    if not ids:
        print(f"Error: extracted 0 shipped model IDs for {label}", file=sys.stderr)
        sys.exit(1)

if dump_only:
    print("\nExtracted shipped model IDs:")
    for label, _, _, _, ids in shipped_by_provider:
        print(f"  {label}: {ids}")

if not check_live:
    sys.exit(0)

def with_query_param(url, key, value):
    parts = urllib.parse.urlsplit(url)
    params = [(k, v) for k, v in urllib.parse.parse_qsl(parts.query, keep_blank_values=True) if k != key]
    params.append((key, value))
    return urllib.parse.urlunsplit((parts.scheme, parts.netloc, parts.path, urllib.parse.urlencode(params), parts.fragment))

def fetch_ids(url, headers=None, field="data", max_pages=20):
    out = set()
    next_url = url
    seen_urls = set()
    for _ in range(max_pages):
        if not next_url or next_url in seen_urls:
            break
        seen_urls.add(next_url)
        req = urllib.request.Request(next_url, headers=headers or {"User-Agent": "tango-drift-check"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            payload = json.load(resp)
        items = payload.get(field, [])
        for item in items:
            if isinstance(item, dict):
                raw_id = item.get("id") or item.get("name") or ""
                if raw_id:
                    out.add(raw_id.removeprefix("models/"))
        if payload.get("nextPageToken"):
            next_url = with_query_param(url, "nextPageToken", payload["nextPageToken"])
        elif payload.get("has_more") and items:
            last_id = payload.get("last_id") or (items[-1].get("id") if isinstance(items[-1], dict) else None)
            if not last_id:
                break
            next_url = with_query_param(url, "after_id", last_id)
        else:
            break
    return out

missing_any = False
print("\nShipped model catalog check:")
for label, key, url, mk_headers, shipped in shipped_by_provider:
    if not key:
        print(f"  {label}: skipped (API key env var unset)")
        continue
    try:
        live = fetch_ids(url, mk_headers(key))
        missing = [m for m in shipped if m not in live]
        if missing:
            print(f"  {label}: MISSING shipped IDs: {missing}", file=sys.stderr)
            missing_any = True
        else:
            print(f"  {label}: OK ({len(shipped)} shipped IDs present)")
    except Exception as exc:
        print(f"  {label}: error checking catalog: {exc}", file=sys.stderr)
        missing_any = True

if missing_any:
    sys.exit(1)
PY
    then
        STATUS=1
    fi
fi

exit "$STATUS"
