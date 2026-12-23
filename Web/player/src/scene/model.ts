// A scene view's scene as the frame carries it (`SceneUse` in Sources/PaperModel/Scene.swift,
// as JSON: a value is {"type", "value"}), with its inputs' defaults, and the geometry of
// looking at it (`SceneMath` in Sources/PaperEngine/SceneMesh.swift). Matrices are
// column-major Float32Arrays, as GL and simd hold them.

import { own } from "../own.ts";

export type Mat4 = Float32Array;
export type Vec3 = [number, number, number];

export interface SceneValue {
  type: string;
  value: unknown;
}

export interface SceneObject {
  id: string;
  name: string;
  shape: string;
  model?: string;
  /** The group it is in, whose placement it is drawn inside. */
  parent?: string;
  values: Record<string, SceneValue>;
}

export interface SceneUse {
  objects: SceneObject[];
  values: Record<string, SceneValue>;
}

export const SHAPES = ["box", "roundedBox", "sphere", "cylinder", "cone", "capsule", "torus", "plane", "model", "particles", "cloud"] as const;
/** Shapes the Mac has that the page does not draw: an Ocean and a Light are left out (Share
 * says so), a Material is applied before the scene is sent, and a Group only places what
 * is in it. */
export const NOT_DRAWN = ["ocean", "light", "group", "material"];
const DISPLAY: Record<string, string> = {
  box: "Box", roundedBox: "Rounded Box", sphere: "Sphere", cylinder: "Cylinder", cone: "Cone", capsule: "Capsule",
  torus: "Torus", plane: "Plane", model: "Model", particles: "Particles", cloud: "Cloud",
};
/** What a particle can be: a shape made in code. */
export const PARTICLE_SHAPES = ["box", "roundedBox", "sphere", "cylinder", "cone", "capsule", "torus", "plane"];
/** The most copies an emitter draws (`SceneObject.mostParticles`). */
export const MOST_PARTICLES = 20_000;

const num = (value: number): SceneValue => ({ type: "number", value });
const color = (red: number, green: number, blue: number): SceneValue => ({ type: "color", value: { red, green, blue, alpha: 1 } });

/** `SceneObject.inputs`' defaults. */
const OBJECT_DEFAULTS: Record<string, SceneValue> = {
  x: num(0), y: num(0), z: num(0), rotationX: num(0), rotationY: num(0), rotationZ: num(0), scale: num(1),
  scaleX: num(1), scaleY: num(1), scaleZ: num(1), color: color(0.8, 0.8, 0.8), metalness: num(0), roughness: num(0.45),
  visible: { type: "bool", value: true }, opacity: num(1), transmission: num(0), ior: num(1.45), softness: num(0),
  emission: num(0), emissionColor: color(0.8, 0.8, 0.8), texture: { type: "text", value: "" }, textureScale: num(1),
  model: { type: "text", value: "" },
  particle: { type: "text", value: "Sphere" }, count: num(300), time: num(0), spreadX: num(2), spreadY: num(2), spreadZ: num(1),
  velocityX: num(0), velocityY: num(-1), velocityZ: num(0), size: num(0.05), sizeRange: num(0.5), stretch: num(1), sway: num(0), seed: num(0),
  density: num(1), coverage: num(0.5), fluffiness: num(0.6), drift: num(0),
};
/** Inputs that follow another until they are stored (`SceneObject.follows`). */
const FOLLOWS: Record<string, string> = { emissionColor: "color", scaleX: "scale", scaleY: "scale", scaleZ: "scale" };

/** `SceneUse.inputs`' defaults. */
const SCENE_DEFAULTS: Record<string, SceneValue> = {
  cameraYaw: num(0), cameraPitch: num(12), cameraDistance: num(3), fieldOfView: num(35), lightYaw: num(35), lightPitch: num(50),
  lightIntensity: num(3), lightColor: color(1, 1, 1), environment: { type: "text", value: "Studio" }, environmentRotation: num(0),
  environmentIntensity: num(1), backdrop: { type: "bool", value: false }, exposure: num(1), rayTracing: { type: "bool", value: true }, bloom: num(0),
};
export const ENVIRONMENTS = ["Studio", "Daylight", "Sunset", "Night", "Softbox", "Alpenglow"];

/** Reads the frame's JSON; null when it is not a scene. */
export function parseScene(json: string): SceneUse | null {
  let raw: unknown;
  try {
    raw = JSON.parse(json);
  } catch {
    return null;
  }
  if (!raw || typeof raw !== "object") return null;
  const r = raw as { objects?: unknown; values?: unknown };
  const objects: SceneObject[] = [];
  if (Array.isArray(r.objects)) {
    for (const item of r.objects) {
      if (!item || typeof item !== "object") continue;
      const o = item as Record<string, unknown>;
      // A shape this page does not know is left out, not drawn as a box.
      if (typeof o.shape !== "string" || !((SHAPES as readonly string[]).includes(o.shape) || NOT_DRAWN.includes(o.shape))) continue;
      const shape = o.shape;
      objects.push({
        id: typeof o.id === "string" ? o.id : "",
        name: typeof o.name === "string" ? o.name : "Object",
        shape,
        ...(typeof o.model === "string" ? { model: o.model } : {}),
        ...(typeof o.parentID === "string" ? { parent: o.parentID } : {}),
        values: valuesOf(o.values),
      });
    }
  }
  return { objects, values: valuesOf(r.values) };
}

function valuesOf(raw: unknown): Record<string, SceneValue> {
  // No prototype: a value named "__proto__" or "constructor" is only a value here.
  const out = Object.create(null) as Record<string, SceneValue>;
  if (!raw || typeof raw !== "object") return out;
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    if (value && typeof value === "object" && typeof (value as SceneValue).type === "string") out[key] = value as SceneValue;
  }
  return out;
}

// MARK: Values

export function numberOf(value: SceneValue | undefined): number {
  if (!value) return 0;
  switch (value.type) {
    case "number":
      return typeof value.value === "number" ? value.value : Number(value.value) || 0;
    case "bool":
      return value.value === true ? 1 : 0;
    case "text": {
      const n = Number.parseFloat(String(value.value));
      return Number.isFinite(n) ? n : 0;
    }
    default:
      return 0;
  }
}

export function boolOf(value: SceneValue | undefined): boolean {
  if (!value) return false;
  if (value.type === "bool") return value.value === true;
  if (value.type === "number") return typeof value.value === "number" && value.value !== 0;
  if (value.type === "text") return String(value.value).toLowerCase() === "true";
  return false;
}

export function textOf(value: SceneValue | undefined): string {
  if (!value) return "";
  if (value.type === "text") return String(value.value ?? "");
  if (value.type === "number" && typeof value.value === "number") return String(value.value);
  if (value.type === "bool") return value.value === true ? "true" : "false";
  return "";
}

/** A stored color as its red, green and blue (sRGB, 0…1); black when it is not one. */
export function colorOf(value: SceneValue | undefined): Vec3 {
  if (!value || value.type !== "color" || !value.value || typeof value.value !== "object") return [0, 0, 0];
  const c = value.value as { red?: unknown; green?: unknown; blue?: unknown };
  const f = (v: unknown): number => (typeof v === "number" ? v : 0);
  return [f(c.red), f(c.green), f(c.blue)];
}

export function objectValue(object: SceneObject, input: string): SceneValue {
  const stored = own(object.values, input);
  if (stored) return stored;
  const leader = own(FOLLOWS, input);
  if (leader) return objectValue(object, leader);
  return own(OBJECT_DEFAULTS, input) ?? num(0);
}

export const objectNumber = (object: SceneObject, input: string): number => numberOf(objectValue(object, input));

export function sceneValue(scene: SceneUse, input: string): SceneValue {
  return own(scene.values, input) ?? own(SCENE_DEFAULTS, input) ?? num(0);
}

export const sceneNumber = (scene: SceneUse, input: string): number => numberOf(sceneValue(scene, input));

/** The model it shows: the one its Model input brings, else the file chosen for it. */
export function modelName(object: SceneObject): string | null {
  const cabled = textOf(objectValue(object, "model")).trim();
  if (cabled !== "") return cabled;
  return object.model && object.model !== "" ? object.model : null;
}

export function textureName(object: SceneObject): string | null {
  const name = textOf(objectValue(object, "texture")).trim();
  return name === "" ? null : name;
}

/** The environment when it is not one of the presets. */
export function environmentFile(scene: SceneUse): string | null {
  const name = textOf(sceneValue(scene, "environment")).trim();
  return name === "" || ENVIRONMENTS.includes(name) ? null : name;
}

/** `SceneObject.Shape(named:)`: by its raw value or its display name, letters only. */
export function shapeNamed(name: string): string | null {
  const wanted = name.toLowerCase().replace(/[^\p{L}]/gu, "");
  for (const shape of SHAPES) {
    if (shape.toLowerCase() === wanted || DISPLAY[shape]!.toLowerCase().replace(/[^\p{L}]/gu, "") === wanted) return shape;
  }
  return null;
}

/** `Double.whole`: rounded, clamped, 0 when not finite. */
export function whole(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.round(Math.min(Math.max(value, -1e15), 1e15));
}

/** `SceneRendering.clamp`: the low end when not finite. */
export function clamp(value: number, low: number, high: number): number {
  if (!Number.isFinite(value)) return low;
  return Math.min(Math.max(Math.fround(value), low), high);
}

/** A stored color (sRGB) as the light it stands for (`SceneRendering.linear`). */
export function linear(c: Vec3): Vec3 {
  const channel = (v: number): number => {
    const x = clamp(v, 0, 1);
    return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
  };
  return [channel(c[0]), channel(c[1]), channel(c[2])];
}

// MARK: Matrices

export function identity(): Mat4 {
  const m = new Float32Array(16);
  m[0] = m[5] = m[10] = m[15] = 1;
  return m;
}

/** a · b. */
export function mul(a: Mat4, b: Mat4): Mat4 {
  const out = new Float32Array(16);
  for (let c = 0; c < 4; c++) {
    for (let r = 0; r < 4; r++) {
      let s = 0;
      for (let k = 0; k < 4; k++) s += a[k * 4 + r]! * b[c * 4 + k]!;
      out[c * 4 + r] = s;
    }
  }
  return out;
}

/** A matrix from its rows, as `simd_float4x4(rows:)`. */
export function fromRows(rows: number[][]): Mat4 {
  const m = new Float32Array(16);
  for (let r = 0; r < 4; r++) for (let c = 0; c < 4; c++) m[c * 4 + r] = rows[r]![c]!;
  return m;
}

export function invert(m: Mat4): Mat4 | null {
  const a = Array.from(m, (v) => v);
  const inv = new Array<number>(16);
  inv[0] = a[5]! * a[10]! * a[15]! - a[5]! * a[11]! * a[14]! - a[9]! * a[6]! * a[15]! + a[9]! * a[7]! * a[14]! + a[13]! * a[6]! * a[11]! - a[13]! * a[7]! * a[10]!;
  inv[4] = -a[4]! * a[10]! * a[15]! + a[4]! * a[11]! * a[14]! + a[8]! * a[6]! * a[15]! - a[8]! * a[7]! * a[14]! - a[12]! * a[6]! * a[11]! + a[12]! * a[7]! * a[10]!;
  inv[8] = a[4]! * a[9]! * a[15]! - a[4]! * a[11]! * a[13]! - a[8]! * a[5]! * a[15]! + a[8]! * a[7]! * a[13]! + a[12]! * a[5]! * a[11]! - a[12]! * a[7]! * a[9]!;
  inv[12] = -a[4]! * a[9]! * a[14]! + a[4]! * a[10]! * a[13]! + a[8]! * a[5]! * a[14]! - a[8]! * a[6]! * a[13]! - a[12]! * a[5]! * a[10]! + a[12]! * a[6]! * a[9]!;
  inv[1] = -a[1]! * a[10]! * a[15]! + a[1]! * a[11]! * a[14]! + a[9]! * a[2]! * a[15]! - a[9]! * a[3]! * a[14]! - a[13]! * a[2]! * a[11]! + a[13]! * a[3]! * a[10]!;
  inv[5] = a[0]! * a[10]! * a[15]! - a[0]! * a[11]! * a[14]! - a[8]! * a[2]! * a[15]! + a[8]! * a[3]! * a[14]! + a[12]! * a[2]! * a[11]! - a[12]! * a[3]! * a[10]!;
  inv[9] = -a[0]! * a[9]! * a[15]! + a[0]! * a[11]! * a[13]! + a[8]! * a[1]! * a[15]! - a[8]! * a[3]! * a[13]! - a[12]! * a[1]! * a[11]! + a[12]! * a[3]! * a[9]!;
  inv[13] = a[0]! * a[9]! * a[14]! - a[0]! * a[10]! * a[13]! - a[8]! * a[1]! * a[14]! + a[8]! * a[2]! * a[13]! + a[12]! * a[1]! * a[10]! - a[12]! * a[2]! * a[9]!;
  inv[2] = a[1]! * a[6]! * a[15]! - a[1]! * a[7]! * a[14]! - a[5]! * a[2]! * a[15]! + a[5]! * a[3]! * a[14]! + a[13]! * a[2]! * a[7]! - a[13]! * a[3]! * a[6]!;
  inv[6] = -a[0]! * a[6]! * a[15]! + a[0]! * a[7]! * a[14]! + a[4]! * a[2]! * a[15]! - a[4]! * a[3]! * a[14]! - a[12]! * a[2]! * a[7]! + a[12]! * a[3]! * a[6]!;
  inv[10] = a[0]! * a[5]! * a[15]! - a[0]! * a[7]! * a[13]! - a[4]! * a[1]! * a[15]! + a[4]! * a[3]! * a[13]! + a[12]! * a[1]! * a[7]! - a[12]! * a[3]! * a[5]!;
  inv[14] = -a[0]! * a[5]! * a[14]! + a[0]! * a[6]! * a[13]! + a[4]! * a[1]! * a[14]! - a[4]! * a[2]! * a[13]! - a[12]! * a[1]! * a[6]! + a[12]! * a[2]! * a[5]!;
  inv[3] = -a[1]! * a[6]! * a[11]! + a[1]! * a[7]! * a[10]! + a[5]! * a[2]! * a[11]! - a[5]! * a[3]! * a[10]! - a[9]! * a[2]! * a[7]! + a[9]! * a[3]! * a[6]!;
  inv[7] = a[0]! * a[6]! * a[11]! - a[0]! * a[7]! * a[10]! - a[4]! * a[2]! * a[11]! + a[4]! * a[3]! * a[10]! + a[8]! * a[2]! * a[7]! - a[8]! * a[3]! * a[6]!;
  inv[11] = -a[0]! * a[5]! * a[11]! + a[0]! * a[7]! * a[9]! + a[4]! * a[1]! * a[11]! - a[4]! * a[3]! * a[9]! - a[8]! * a[1]! * a[7]! + a[8]! * a[3]! * a[5]!;
  inv[15] = a[0]! * a[5]! * a[10]! - a[0]! * a[6]! * a[9]! - a[4]! * a[1]! * a[10]! + a[4]! * a[2]! * a[9]! + a[8]! * a[1]! * a[6]! - a[8]! * a[2]! * a[5]!;
  const det = a[0]! * inv[0]! + a[1]! * inv[4]! + a[2]! * inv[8]! + a[3]! * inv[12]!;
  if (!Number.isFinite(det) || det === 0) return null;
  const out = new Float32Array(16);
  for (let i = 0; i < 16; i++) out[i] = inv[i]! / det;
  return out;
}

export function transpose(m: Mat4): Mat4 {
  const out = new Float32Array(16);
  for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) out[c * 4 + r] = m[r * 4 + c]!;
  return out;
}

export const isFiniteMatrix = (m: Mat4): boolean => m.every((v) => Number.isFinite(v));

/** `SceneMath.finite`: a number a matrix can hold. */
function finite(value: number, fallback = 0, limit = 1e6): number {
  if (!Number.isFinite(value)) return fallback;
  return Math.min(Math.max(Math.fround(value), -limit), limit);
}

export function translation(x: number, y: number, z: number): Mat4 {
  const m = identity();
  m[12] = x;
  m[13] = y;
  m[14] = z;
  return m;
}

export function scaling(x: number, y: number, z: number): Mat4 {
  const m = identity();
  m[0] = x;
  m[5] = y;
  m[10] = z;
  return m;
}

/** `simd_float4x4(simd_quatf(angle:axis:))` round a unit axis. */
export function rotation(degrees: number, axis: Vec3): Mat4 {
  const half = (degrees * Math.PI) / 180 / 2;
  const s = Math.sin(half);
  const x = axis[0] * s, y = axis[1] * s, z = axis[2] * s, w = Math.cos(half);
  const m = identity();
  m[0] = 1 - 2 * (y * y + z * z);
  m[1] = 2 * (x * y + z * w);
  m[2] = 2 * (x * z - y * w);
  m[4] = 2 * (x * y - z * w);
  m[5] = 1 - 2 * (x * x + z * z);
  m[6] = 2 * (y * z + x * w);
  m[8] = 2 * (x * z + y * w);
  m[9] = 2 * (y * z - x * w);
  m[10] = 1 - 2 * (x * x + y * y);
  return m;
}

/** A direction by yaw (0 in front, +z; 90 to the right, +x) and pitch above the horizon. */
export function direction(yawDegrees: number, pitchDegrees: number): Vec3 {
  const yaw = (finite(yawDegrees) * Math.PI) / 180;
  const pitch = (Math.min(Math.max(finite(pitchDegrees), -89), 89) * Math.PI) / 180;
  return [Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), Math.cos(yaw) * Math.cos(pitch)];
}

export const isOrthographic = (scene: SceneUse): boolean => boolOf(sceneValue(scene, "cameraOrthographic"));

/** From the orbit target to the camera. With no perspective it can look straight down or up. */
export function cameraDirection(scene: SceneUse): Vec3 {
  const pitch = sceneNumber(scene, "cameraPitch");
  if (isOrthographic(scene) && Math.abs(pitch) >= 90) return [0, pitch < 0 ? -1 : 1, 0];
  return direction(sceneNumber(scene, "cameraYaw"), pitch);
}

export function cameraPosition(scene: SceneUse): Vec3 {
  const distance = Math.min(Math.max(finite(sceneNumber(scene, "cameraDistance"), 3), 0.05), 1000);
  const d = cameraDirection(scene);
  const target = (axis: string): number => finite(sceneNumber(scene, "cameraTarget" + axis));
  return [target("X") + d[0] * distance, target("Y") + d[1] * distance, target("Z") + d[2] * distance];
}

function normalize(v: Vec3): Vec3 {
  const l = Math.hypot(v[0], v[1], v[2]);
  return l > 0 ? [v[0] / l, v[1] / l, v[2] / l] : [0, 0, 0];
}
const cross = (a: Vec3, b: Vec3): Vec3 => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const dot = (a: Vec3, b: Vec3): number => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

/** From the scene's space to the camera's, which looks at its orbit target. */
export function viewMatrix(scene: SceneUse): Mat4 {
  const eye = cameraPosition(scene);
  const toEye = cameraDirection(scene);
  const level = direction(sceneNumber(scene, "cameraYaw"), 0);
  const forward: Vec3 = [-toEye[0], -toEye[1], -toEye[2]];
  const right = normalize(cross([-level[0], -level[1], -level[2]], [0, 1, 0]));
  const up = cross(right, forward);
  return fromRows([
    [right[0], right[1], right[2], -dot(right, eye)],
    [up[0], up[1], up[2], -dot(up, eye)],
    [-forward[0], -forward[1], -forward[2], dot(forward, eye)],
    [0, 0, 0, 1],
  ]);
}

/** The perspective (Metal's depth, 0 at near to 1 at far); the field of view is across
 * the view's shorter side. */
export function projectionMatrix(scene: SceneUse, aspect: number): Mat4 {
  const a = Number.isFinite(aspect) && aspect > 0 ? aspect : 1;
  const field = (Math.min(Math.max(finite(sceneNumber(scene, "fieldOfView"), 35), 5), 150) * Math.PI) / 180;
  const half = Math.tan(field / 2);
  const vertical = a >= 1 ? half : half / a;
  const near = 0.05, far = 2000;
  if (isOrthographic(scene)) {
    // As wide as the perspective is at the orbit target.
    const span = vertical * Math.min(Math.max(finite(sceneNumber(scene, "cameraDistance"), 3), 0.05), 1000);
    return fromRows([
      [1 / (span * a), 0, 0, 0],
      [0, 1 / span, 0, 0],
      [0, 0, 1 / (near - far), near / (near - far)],
      [0, 0, 0, 1],
    ]);
  }
  return fromRows([
    [1 / (vertical * a), 0, 0, 0],
    [0, 1 / vertical, 0, 0],
    [0, 0, far / (near - far), (near * far) / (near - far)],
    [0, 0, -1, 0],
  ]);
}

export function objectSize(object: SceneObject): Vec3 {
  const along = (input: string): number => Math.min(Math.max(finite(objectNumber(object, input), 1), 0), 1e4);
  // A group is scaled evenly, so what is in it is never sheared.
  if (object.shape === "group") return [along("scale"), along("scale"), along("scale")];
  return [along("scaleX"), along("scaleY"), along("scaleZ")];
}

/** Scaled, turned (round z, then x, then y) and moved. */
export function placement(object: SceneObject): Mat4 {
  const size = objectSize(object);
  let m = translation(finite(objectNumber(object, "x")), finite(objectNumber(object, "y")), finite(objectNumber(object, "z")));
  m = mul(m, rotation(finite(objectNumber(object, "rotationY")), [0, 1, 0]));
  m = mul(m, rotation(finite(objectNumber(object, "rotationX")), [1, 0, 0]));
  m = mul(m, rotation(finite(objectNumber(object, "rotationZ")), [0, 0, 1]));
  return mul(m, scaling(size[0], size[1], size[2]));
}

/** Where each object is in the scene and whether it shows: its own placement inside its
 * groups', as the Mac's `SceneSpace` chains them. A group hidden hides what is in it. */
export function placements(scene: SceneUse): Map<string, { world: Mat4; visible: boolean }> {
  const groups = new Map<string, SceneObject>();
  for (const object of scene.objects) if (object.shape === "group") groups.set(object.id, object);
  const placed = new Map<string, { world: Mat4; visible: boolean }>();
  const place = (object: SceneObject, seen: Set<string>): { world: Mat4; visible: boolean } => {
    const known = placed.get(object.id);
    if (known) return known;
    seen.add(object.id);
    const group = object.parent !== undefined && !seen.has(object.parent) ? groups.get(object.parent) : undefined;
    const outer = group ? place(group, seen) : null;
    const local = placement(object);
    const world = outer ? mul(outer.world, local) : local;
    const shown = (outer?.visible ?? true) && boolOf(objectValue(object, "visible")) && world.every(Number.isFinite);
    const result = { world, visible: shown };
    placed.set(object.id, result);
    return result;
  };
  for (const object of scene.objects) if (object.shape !== "material") place(object, new Set());
  return placed;
}
