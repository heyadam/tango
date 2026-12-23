// The bundle's `scenes` section (Web/SCENES.md, `SceneBake` in Sources/PaperRender): its
// types, and its blobs read back into what GL takes.

export interface SceneBlob {
  /** Bytes once inflated. */
  bytes: number;
  /** Raw DEFLATE (`DecompressionStream("deflate-raw")`). */
  deflated: boolean;
  /** Dealt into this many planes, each byte the difference from the one before it. */
  planes?: number | null;
  /** Base64. */
  data: string;
}

export interface SceneMeshData {
  vertices: number;
  indices: number;
  index32: boolean;
  low: number[];
  high: number[];
  uvLow: number[];
  uvHigh: number[];
  data: SceneBlob;
}

export interface ScenePartData {
  mesh: string;
  transform: number[];
  color?: number[] | null;
  metalness?: number | null;
  roughness?: number | null;
  picture?: string | null;
}

export interface SceneModelData {
  parts: ScenePartData[];
  problem?: string | null;
}

export interface SceneMaterialData {
  baseColor?: string | null;
  normal?: string | null;
  arm?: string | null;
}

export interface ScenePictureData {
  type: string;
  width: number;
  height: number;
  data: string;
}

export interface SceneEnvironmentData {
  format: "rgb9e5";
  width: number;
  height: number;
  radiance: SceneBlob;
  blurredWidth: number;
  blurredHeight: number;
  levels: number;
  blurred: SceneBlob;
}

export interface SceneVolumeData {
  size: number;
  format: "rgba8";
  data: SceneBlob;
}

/** `bundle.scenes`. */
export interface SceneBundle {
  version: number;
  shapes: Record<string, string>;
  meshes: Record<string, SceneMeshData>;
  models: Record<string, SceneModelData>;
  materials: Record<string, SceneMaterialData>;
  modelMaps: Record<string, SceneMaterialData>;
  textures: Record<string, ScenePictureData>;
  environments: Record<string, SceneEnvironmentData>;
  cloudNoise?: SceneVolumeData | null;
}

export function base64Bytes(text: string): Uint8Array {
  const binary = atob(text);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

/** A blob's bytes, inflated when they were deflated. */
export async function blobBytes(blob: SceneBlob): Promise<Uint8Array> {
  const raw = base64Bytes(blob.data);
  if (!blob.deflated) return raw;
  const stream = new Blob([raw as BlobPart]).stream().pipeThrough(new DecompressionStream("deflate-raw"));
  const out = new Uint8Array(await new Response(stream).arrayBuffer());
  if (out.byteLength !== blob.bytes) throw new Error(`a scene blob inflated to ${out.byteLength} bytes, not ${blob.bytes}`);
  return blob.planes && blob.planes > 1 ? gather(out, blob.planes) : out;
}

/** Bytes dealt into planes, each a running difference, put back in their places. */
export function gather(dealt: Uint8Array, planes: number): Uint8Array {
  const count = Math.floor(dealt.byteLength / planes);
  const out = new Uint8Array(dealt.byteLength);
  for (let plane = 0; plane < planes; plane++) {
    let last = 0;
    const from = plane * count;
    for (let i = 0; i < count; i++) {
      last = (last + dealt[from + i]!) & 255;
      out[i * planes + plane] = last;
    }
  }
  return out;
}

/** A mesh as GL takes it: 20-byte points (see `MESH_STRIDE`) and indices. */
export interface DecodedMesh {
  vertices: Uint8Array;
  indices: Uint16Array | Uint32Array;
  vertexCount: number;
  low: [number, number, number];
  size: [number, number, number];
  uvLow: [number, number];
  uvSize: [number, number];
}

export const MESH_STRIDE = 20;

export function decodeMesh(mesh: SceneMeshData, bytes: Uint8Array): DecodedMesh {
  const vertexBytes = mesh.vertices * MESH_STRIDE;
  const indexBytes = mesh.indices * (mesh.index32 ? 4 : 2);
  if (bytes.byteLength < vertexBytes + indexBytes) throw new Error("a scene mesh is shorter than it says");
  // Copied so the indices start where their type can be read.
  const vertices = bytes.slice(0, vertexBytes);
  const tail = bytes.slice(vertexBytes, vertexBytes + indexBytes);
  const indices = mesh.index32 ? new Uint32Array(tail.buffer, 0, mesh.indices) : new Uint16Array(tail.buffer, 0, mesh.indices);
  const v3 = (a: number[], i: number): number => (Number.isFinite(a[i]) ? a[i]! : 0);
  return {
    vertices,
    indices,
    vertexCount: mesh.vertices,
    low: [v3(mesh.low, 0), v3(mesh.low, 1), v3(mesh.low, 2)],
    size: [v3(mesh.high, 0) - v3(mesh.low, 0), v3(mesh.high, 1) - v3(mesh.low, 1), v3(mesh.high, 2) - v3(mesh.low, 2)],
    uvLow: [v3(mesh.uvLow, 0), v3(mesh.uvLow, 1)],
    uvSize: [v3(mesh.uvHigh, 0) - v3(mesh.uvLow, 0), v3(mesh.uvHigh, 1) - v3(mesh.uvLow, 1)],
  };
}

/** One point of a decoded mesh, as the vertex shader reads it; for tests. */
export function meshPoint(mesh: DecodedMesh, index: number): { position: number[]; normal: number[]; uv: number[] } {
  const view = new DataView(mesh.vertices.buffer, mesh.vertices.byteOffset + index * MESH_STRIDE, MESH_STRIDE);
  const u = (at: number): number => view.getUint16(at, true) / 65535;
  const s = (at: number): number => Math.max(view.getInt16(at, true) / 32767, -1);
  return {
    position: [0, 1, 2].map((i) => mesh.low[i]! + u(i * 2) * mesh.size[i]!),
    normal: [s(8), s(10), s(12)],
    uv: [mesh.uvLow[0] + u(16) * mesh.uvSize[0], mesh.uvLow[1] + u(18) * mesh.uvSize[1]],
  };
}

/** GL's RGB9_E5 as light; for tests and for reading a pixel of an HDRI. */
export function rgb9e5(word: number): [number, number, number] {
  const scale = Math.pow(2, (word >>> 27) - 15 - 9);
  return [(word & 511) * scale, ((word >>> 9) & 511) * scale, ((word >>> 18) & 511) * scale];
}

/** An environment's pixels: the sharp picture, and each blurred level. */
export interface DecodedEnvironment {
  width: number;
  height: number;
  radiance: Uint32Array;
  levels: Array<{ width: number; height: number; pixels: Uint32Array }>;
}

export function decodeEnvironment(environment: SceneEnvironmentData, radiance: Uint8Array, blurred: Uint8Array): DecodedEnvironment {
  if (environment.format !== "rgb9e5") throw new Error(`an environment in ${environment.format} cannot be read`);
  const words = (bytes: Uint8Array, offset: number, count: number): Uint32Array => {
    if (offset + count * 4 > bytes.byteLength) throw new Error("an environment is shorter than it says");
    return new Uint32Array(bytes.slice(offset, offset + count * 4).buffer);
  };
  const levels: DecodedEnvironment["levels"] = [];
  let offset = 0;
  for (let level = 0; level < environment.levels; level++) {
    const width = Math.max(environment.blurredWidth >> level, 1);
    const height = Math.max(environment.blurredHeight >> level, 1);
    levels.push({ width, height, pixels: words(blurred, offset, width * height) });
    offset += width * height * 4;
  }
  return { width: environment.width, height: environment.height, radiance: words(radiance, 0, environment.width * environment.height), levels };
}

/** Whether a section has anything to draw with. */
export function isSceneBundle(value: unknown): value is SceneBundle {
  if (!value || typeof value !== "object") return false;
  const v = value as Partial<SceneBundle>;
  return typeof v.version === "number" && !!v.meshes && typeof v.meshes === "object" && !!v.shapes;
}
