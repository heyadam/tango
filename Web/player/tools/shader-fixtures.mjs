// Gives recordings the GLSL of their shader views, until the export writes it: pairs each
// source a recording's manifest lists with the translation `ShaderTranslatorTests` dumped
// (TANGO_DUMP_SHADERS=<dump> swift test --filter ShaderTranslatorTests), and writes
// shaders.json beside the manifest in the shape of `ShaderTranslator.Output`.
//   node tools/shader-fixtures.mjs <dump folder> <recordings folder>
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [dump, recordings] = process.argv.slice(2);
if (!dump || !recordings) {
  console.error("usage: node tools/shader-fixtures.mjs <dump folder> <recordings folder>");
  process.exit(2);
}
const vertex = readFileSync(join(dump, "tango.vert"), "utf8");
const bySource = new Map();
for (const file of readdirSync(dump).filter((f) => f.endsWith(".metal"))) {
  const frag = join(dump, file.replace(/\.metal$/, ".frag"));
  if (existsSync(frag)) bySource.set(readFileSync(join(dump, file), "utf8").trim(), { name: file, fragment: readFileSync(frag, "utf8") });
}

const KINDS = { float: "float", int: "int", bool: "bool", vec2: "float2", vec3: "float3", vec4: "float4" };

/** Each member's default from the Metal source's `struct Inputs { float radius = 22; … }`. */
function defaults(metal) {
  const body = /struct\s+Inputs\s*\{([\s\S]*?)\}/.exec(metal)?.[1] ?? "";
  const found = {};
  for (const [, , name, value] of body.matchAll(/(float[234]?|half[234]?|int|bool)\s+(\w+)\s*=\s*([^;]+);/g)) {
    // The numbers inside a constructor (`float4(1, 1, 1, 0.2)`), not its name's digit.
    const text = value.trim().replace(/^[A-Za-z_]\w*\s*\(/, "(");
    if (text === "true" || text === "false") found[name] = text === "true";
    else found[name] = (text.match(/-?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) ?? []).map(Number);
  }
  return found;
}

function uses(fragment, call) {
  return fragment.split(call).length - 1 > 1; // the prelude defines it once
}

for (const id of readdirSync(recordings)) {
  const manifestPath = join(recordings, id, "manifest.json");
  if (!existsSync(manifestPath)) continue;
  const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  const out = [];
  for (const { source } of manifest.shaders ?? []) {
    const found = bySource.get(source.trim());
    if (!found) {
      console.log(`${id}: no translation for a shader (${source.length} characters)`);
      continue;
    }
    const given = defaults(source);
    const uniforms = [...found.fragment.matchAll(/uniform\s+(float|int|bool|vec2|vec3|vec4)\s+(u_in_\w+)\s*;/g)].map(([, type, name]) => {
      const input = name.slice("u_in_".length);
      const value = given[input];
      return { name, input, kind: KINDS[type], defaultValue: Array.isArray(value) && value.length === 1 ? value[0] : value };
    });
    out.push({ source, fragment: found.fragment, vertex, uniforms, readsContent: uses(found.fragment, "tango_content("), readsBehind: uses(found.fragment, "tango_behind("), from: found.name });
    console.log(`${id}: ${found.name}`);
  }
  writeFileSync(join(recordings, id, "shaders.json"), JSON.stringify(out, null, 2));
}
