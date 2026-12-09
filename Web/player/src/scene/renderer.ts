// Draws scene views with WebGL2 in the page's own GL context, as `SceneSurface` draws them
// with Metal without rays: four samples a pixel into a picture of light (16-bit floats where
// the browser can draw into them), depth, then bloom and toning into a picture the layer
// renderer composites. Each view's picture is kept and drawn again only when its scene, its
// size or what it reads changed. Every piece of GL state changed here is put back.

import { type Mat4, parseScene, type SceneUse } from "./model.ts";
import { own } from "../own.ts";
import {
  type DecodedEnvironment,
  type DecodedMesh,
  MESH_STRIDE,
  type SceneBundle,
  blobBytes,
  decodeEnvironment,
  decodeMesh,
  base64Bytes,
} from "./data.ts";
import { type Item, type Part, type Plan, type Resolver, plan } from "./draw.ts";
import {
  BACKDROP_FRAGMENT,
  BACKDROP_VERTEX,
  CLOUD_FRAGMENT,
  PARTICLE_VERTEX,
  POST_BLUR,
  POST_BRIGHT,
  POST_TONE,
  POST_VERTEX,
  SCENE_FRAGMENT,
  SCENE_VERTEX,
} from "./shaders.ts";

export interface SceneRendererOptions {
  /** Steps a cloud is marched in (the Mac's: 56). Fewer is faster and coarser. */
  cloudSteps?: number;
  /** The most pixels one scene view is drawn with (the iPhone player's: 2048 × 2048). */
  mostPixels?: number;
  /** Samples a pixel (the Mac's: 4); fewer where the GPU has fewer. */
  samples?: number;
}

/** A scene view's picture: premultiplied sRGB, row 0 at the top. */
export interface SceneTexture {
  texture: WebGLTexture;
  width: number;
  height: number;
  /** Pixels a point it was drawn with. */
  scale: number;
}

/** Texture units the scene programs read. */
const UNIT = { picture: 0, bumps: 1, arm: 2, radiance: 3, blurred: 4, solidDepth: 5, noise: 6 } as const;
const UNITS = 7;

/** What the bundle holds, decoded on the CPU: ready for GL as soon as there is one. */
export class SceneAssets {
  readonly bundle: SceneBundle;
  readonly meshes = new Map<string, DecodedMesh>();
  readonly environments = new Map<string, DecodedEnvironment>();
  readonly pictures = new Map<string, ImageBitmap | HTMLImageElement>();
  noise: Uint8Array | null = null;
  noiseSize = 0;
  readonly problems: string[] = [];
  readonly ready: Promise<void>;

  constructor(bundle: SceneBundle) {
    this.bundle = bundle;
    this.ready = this.load();
  }

  private async load(): Promise<void> {
    const jobs: Array<Promise<void>> = [];
    const attempt = (what: string, job: () => Promise<void>): void => {
      jobs.push(job().catch((error: unknown) => void this.problems.push(`${what}: ${String(error)}`)));
    };
    for (const [key, mesh] of Object.entries(this.bundle.meshes ?? {})) {
      attempt(`mesh ${key}`, async () => void this.meshes.set(key, decodeMesh(mesh, await blobBytes(mesh.data))));
    }
    const environments = new Map<string, Promise<DecodedEnvironment>>();
    for (const [name, environment] of Object.entries(this.bundle.environments ?? {})) {
      // The same HDRI under two names is decoded once.
      const key = environment.radiance.data.slice(0, 64) + environment.radiance.data.length;
      let decoding = environments.get(key);
      if (!decoding) {
        decoding = Promise.all([blobBytes(environment.radiance), blobBytes(environment.blurred)]).then(([r, b]) => decodeEnvironment(environment, r, b));
        environments.set(key, decoding);
      }
      const shared = decoding;
      attempt(`environment ${name}`, async () => void this.environments.set(name, await shared));
    }
    for (const [key, picture] of Object.entries(this.bundle.textures ?? {})) {
      attempt(`picture ${key}`, async () => void this.pictures.set(key, await decodePicture(picture.type, picture.data)));
    }
    const noise = this.bundle.cloudNoise;
    if (noise && noise.format === "rgba8") {
      attempt("cloud noise", async () => {
        const bytes = await blobBytes(noise.data);
        if (bytes.byteLength !== noise.size ** 3 * 4) throw new Error("the cloud noise is not the size it says");
        this.noise = bytes;
        this.noiseSize = noise.size;
      });
    }
    await Promise.all(jobs);
  }

  /** What names in a scene stand for, in this bundle. */
  resolver(): Resolver {
    const b = this.bundle;
    const parts = new Map<string, Part[]>();
    const material = (m: { baseColor?: string | null; normal?: string | null; arm?: string | null } | undefined) =>
      m ? { baseColor: m.baseColor ?? null, normal: m.normal ?? null, arm: m.arm ?? null } : null;
    return {
      shape: (shape) => {
        const mesh = own(b.shapes, shape);
        return mesh && this.meshes.has(mesh) ? mesh : null;
      },
      model: (name) => {
        const known = parts.get(name);
        if (known) return known;
        const model = own(b.models, name.trim());
        if (!model) return null;
        const made: Part[] = [];
        for (const p of model.parts) {
          if (!this.meshes.has(p.mesh) || p.transform.length !== 16) continue;
          made.push({
            mesh: p.mesh,
            transform: new Float32Array(p.transform) as Mat4,
            color: p.color && p.color.length >= 3 ? [p.color[0]!, p.color[1]!, p.color[2]!] : null,
            metalness: p.metalness ?? null,
            roughness: p.roughness ?? null,
            picture: p.picture ?? null,
            normalMap: null,
            armMap: null,
            isOpen: false,
          });
        }
        parts.set(name, made);
        return made;
      },
      material: (name) => material(own(b.materials, name.trim())),
      modelMaps: (name) => material(own(b.modelMaps, name.trim())),
      hasEnvironment: (name) => this.environments.has(name.trim()),
    };
  }
}

async function decodePicture(type: string, data: string): Promise<ImageBitmap | HTMLImageElement> {
  const blob = new Blob([base64Bytes(data) as BlobPart], { type });
  if (typeof createImageBitmap === "function") {
    // As stored: no colour management (a normal map is numbers), not premultiplied.
    return createImageBitmap(blob, { premultiplyAlpha: "none", colorSpaceConversion: "none" });
  }
  const image = new Image();
  image.src = URL.createObjectURL(blob);
  await image.decode();
  return image;
}

// MARK: GL programs

class Program {
  readonly program: WebGLProgram;
  private readonly locations = new Map<string, WebGLUniformLocation | null>();
  private readonly gl: WebGL2RenderingContext;

  constructor(gl: WebGL2RenderingContext, vertex: string, fragment: string, samplers: Record<string, number> = {}) {
    this.gl = gl;
    const compile = (type: number, source: string): WebGLShader => {
      const shader = gl.createShader(type);
      if (!shader) throw new Error("could not create a shader");
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS) && !gl.isContextLost()) {
        throw new Error(`a scene shader did not compile: ${gl.getShaderInfoLog(shader)}`);
      }
      return shader;
    };
    const program = gl.createProgram();
    if (!program) throw new Error("could not create a program");
    const v = compile(gl.VERTEX_SHADER, vertex);
    const f = compile(gl.FRAGMENT_SHADER, fragment);
    gl.attachShader(program, v);
    gl.attachShader(program, f);
    gl.linkProgram(program);
    gl.deleteShader(v);
    gl.deleteShader(f);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS) && !gl.isContextLost()) {
      throw new Error(`a scene program did not link: ${gl.getProgramInfoLog(program)}`);
    }
    this.program = program;
    gl.useProgram(program);
    for (const [name, unit] of Object.entries(samplers)) {
      const at = gl.getUniformLocation(program, name);
      if (at) gl.uniform1i(at, unit);
    }
  }

  at(name: string): WebGLUniformLocation | null {
    let found = this.locations.get(name);
    if (found === undefined) {
      found = this.gl.getUniformLocation(this.program, name);
      this.locations.set(name, found);
    }
    return found;
  }

  v4(name: string, v: ArrayLike<number>): void {
    const at = this.at(name);
    if (at) this.gl.uniform4fv(at, v as Float32List);
  }

  m4(name: string, m: Float32Array): void {
    const at = this.at(name);
    if (at) this.gl.uniformMatrix4fv(at, false, m);
  }

  f(name: string, ...v: number[]): void {
    const at = this.at(name);
    if (!at) return;
    if (v.length === 1) this.gl.uniform1f(at, v[0]!);
    else if (v.length === 2) this.gl.uniform2f(at, v[0]!, v[1]!);
    else if (v.length === 3) this.gl.uniform3f(at, v[0]!, v[1]!, v[2]!);
  }

  i(name: string, v: number): void {
    const at = this.at(name);
    if (at) this.gl.uniform1i(at, v);
  }
}

const SCENE_SAMPLERS = { u_picture: UNIT.picture, u_bumps: UNIT.bumps, u_arm: UNIT.arm, u_radiance: UNIT.radiance, u_blurred: UNIT.blurred };
const CLOUD_SAMPLERS = { u_radiance: UNIT.radiance, u_blurred: UNIT.blurred, u_solidDepth: UNIT.solidDepth, u_noise: UNIT.noise };

interface GPUMesh {
  vao: WebGLVertexArrayObject;
  buffers: WebGLBuffer[];
  count: number;
  type: number;
  mesh: DecodedMesh;
}

interface GPUEnvironment {
  radiance: WebGLTexture;
  blurred: WebGLTexture;
}

/** One view's targets, at one size. */
interface Targets {
  width: number;
  height: number;
  samples: WebGLFramebuffer;
  color: WebGLRenderbuffer;
  depth: WebGLRenderbuffer;
  light: WebGLTexture;
  lightFramebuffer: WebGLFramebuffer;
  solidDepth: WebGLTexture | null;
  solidFramebuffer: WebGLFramebuffer | null;
  bloom: { near: [WebGLTexture, WebGLTexture]; wide: [WebGLTexture, WebGLTexture]; framebuffers: WebGLFramebuffer[]; sizes: Array<[number, number]> } | null;
  output: WebGLTexture;
  outputFramebuffer: WebGLFramebuffer;
}

interface View {
  targets: Targets | null;
  json: string;
  scene: SceneUse | null;
  drawn: string;
  used: number;
}

export class SceneRenderer {
  readonly gl: WebGL2RenderingContext;
  private readonly assets: SceneAssets;
  private readonly resolver: Resolver;
  private readonly options: Required<SceneRendererOptions>;
  private readonly float: boolean;
  private readonly lightFormat: number;
  private readonly samples: number;
  private readonly programs: { scene: Program; particles: Program; cloud: Program; backdrop: Program; bright: Program; blur: Program; tone: Program };
  private readonly meshes = new Map<string, GPUMesh>();
  private readonly textures = new Map<string, WebGLTexture | null>();
  private environment: { name: string; gpu: GPUEnvironment } | null = null;
  private readonly environments = new Map<DecodedEnvironment, GPUEnvironment>();
  private noise: WebGLTexture | null = null;
  private readonly white: WebGLTexture;
  private readonly black: WebGLTexture;
  private readonly blackEnvironment: WebGLTexture;
  private readonly empty3D: WebGLTexture;
  private readonly blankDepth: WebGLTexture;
  private readonly empty: WebGLVertexArrayObject;
  private readonly views = new Map<string, View>();
  /** Milliseconds the last scene took on the CPU to encode; for the page's own measuring. */
  lastEncodeMs = 0;

  constructor(gl: WebGL2RenderingContext, assets: SceneAssets, options: SceneRendererOptions = {}) {
    this.gl = gl;
    this.assets = assets;
    this.resolver = assets.resolver();
    // What making the programs and the small textures changes is put back too.
    const saved = saveState(gl);
    try {
      this.float = gl.getExtension("EXT_color_buffer_float") !== null;
      ({ samples: this.samples, programs: this.programs, white: this.white, black: this.black, blackEnvironment: this.blackEnvironment, empty3D: this.empty3D, blankDepth: this.blankDepth, empty: this.empty } = this.setUp(options));
    } finally {
      restoreState(gl, saved);
    }
    this.lightFormat = this.float ? gl.RGBA16F : gl.RGBA8;
    this.options = { cloudSteps: options.cloudSteps ?? 56, mostPixels: options.mostPixels ?? 2048 * 2048, samples: options.samples ?? 4 };
  }

  private setUp(options: SceneRendererOptions) {
    const gl = this.gl;
    // Light brighter than white needs float targets; without them the scene is drawn in
    // 8 bits, and nothing is bright enough to bloom.
    const lightFormat = this.float ? gl.RGBA16F : gl.RGBA8;
    const supported = gl.getInternalformatParameter(gl.RENDERBUFFER, lightFormat, gl.SAMPLES) as Int32Array | null;
    const most = supported && supported.length > 0 ? Math.max(...supported) : 0;
    const samples = Math.max(Math.min(options.samples ?? 4, most), 0);
    const programs = {
      scene: new Program(gl, SCENE_VERTEX, SCENE_FRAGMENT, SCENE_SAMPLERS),
      particles: new Program(gl, PARTICLE_VERTEX, SCENE_FRAGMENT, SCENE_SAMPLERS),
      cloud: new Program(gl, SCENE_VERTEX, CLOUD_FRAGMENT, CLOUD_SAMPLERS),
      backdrop: new Program(gl, BACKDROP_VERTEX, BACKDROP_FRAGMENT, { u_radiance: UNIT.radiance, u_blurred: UNIT.blurred }),
      bright: new Program(gl, POST_VERTEX, POST_BRIGHT, { u_light: 0 }),
      blur: new Program(gl, POST_VERTEX, POST_BLUR, { u_light: 0 }),
      tone: new Program(gl, POST_VERTEX, POST_TONE, { u_light: 0, u_near: 1, u_wide: 2 }),
    };
    const empty3D = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_3D, empty3D);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    // WebGL refuses a 3D upload with either set (the layer renderer leaves premultiplying on).
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA8, 1, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4));
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    return {
      samples,
      programs,
      white: this.pixel(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255, 255, 255, 255])),
      black: this.pixel(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 0])),
      blackEnvironment: this.pixel(gl.RGB9_E5, gl.RGB, gl.UNSIGNED_INT_5_9_9_9_REV, new Uint32Array([0])),
      empty3D,
      blankDepth: this.pixel(gl.DEPTH_COMPONENT32F, gl.DEPTH_COMPONENT, gl.FLOAT, new Float32Array([1])),
      empty: gl.createVertexArray()!,
    };
  }

  private pixel(internal: number, format: number, type: number, data: ArrayBufferView): WebGLTexture {
    const gl = this.gl;
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, internal, 1, 1, 0, format, type, data);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    return texture;
  }

  /** The picture of the scene view `key` showing `json` at `width` × `height` points,
   * `scale` pixels a point; null when there is nothing to draw it with. */
  draw(key: string, json: string, width: number, height: number, scale: number): SceneTexture | null {
    const gl = this.gl;
    if (gl.isContextLost()) return null;
    const now = typeof performance !== "undefined" ? performance.now() : Date.now();
    let view = this.views.get(key);
    if (!view) {
      view = { targets: null, json: "", scene: null, drawn: "", used: now };
      this.views.set(key, view);
    }
    view.used = now;
    this.forgetUnused(now);
    if (view.json !== json) {
      view.json = json;
      view.scene = parseScene(json);
    }
    const scene = view.scene;
    if (!scene || !(width > 0 && height > 0)) return null;
    // As `SceneSurface.draw` sizes it: whole pixels, no more than the GPU or the budget takes.
    let s = Number.isFinite(scale) && scale > 0 ? Math.min(Math.max(scale, 0.25), 8) : 1;
    const limit = Math.min(4096, gl.getParameter(gl.MAX_RENDERBUFFER_SIZE) as number, gl.getParameter(gl.MAX_TEXTURE_SIZE) as number);
    let pw = Math.min(Math.ceil(width * s), limit);
    let ph = Math.min(Math.ceil(height * s), limit);
    if (pw * ph > this.options.mostPixels) {
      const down = Math.sqrt(this.options.mostPixels / (pw * ph));
      pw = Math.max(Math.floor(pw * down), 1);
      ph = Math.max(Math.floor(ph * down), 1);
    }
    s = Math.min(pw / width, ph / height);
    const stamp = `${pw}x${ph}|${width}x${height}|${json}`;
    if (view.targets && view.drawn === stamp) {
      return { texture: view.targets.output, width: pw, height: ph, scale: s };
    }
    const started = now;
    const saved = saveState(gl);
    try {
      if (!view.targets || view.targets.width !== pw || view.targets.height !== ph) {
        if (view.targets) this.deleteTargets(view.targets);
        view.targets = this.makeTargets(pw, ph);
      }
      const targets = view.targets;
      const planned = plan(scene, width / Math.max(height, 0.0001), this.resolver);
      this.render(planned, scene, targets);
      view.drawn = stamp;
      this.lastEncodeMs = (typeof performance !== "undefined" ? performance.now() : Date.now()) - started;
      return { texture: targets.output, width: pw, height: ph, scale: s };
    } finally {
      restoreState(gl, saved);
    }
  }

  // MARK: Drawing

  private render(p: Plan, scene: SceneUse, t: Targets): void {
    const gl = this.gl;
    const file = p.scene.environment[0]! > 0.5 ? this.environmentFor(scene) : null;
    gl.disable(gl.SCISSOR_TEST);
    gl.colorMask(true, true, true, true);
    gl.depthMask(true);
    gl.bindFramebuffer(gl.FRAMEBUFFER, t.samples);
    gl.viewport(0, 0, t.width, t.height);
    gl.clearColor(0, 0, 0, 0);
    gl.clearDepth(1);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.frontFace(gl.CW);
    gl.disable(gl.CULL_FACE);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LESS);
    gl.disable(gl.BLEND);
    gl.blendFuncSeparate(gl.ONE, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.blendEquation(gl.FUNC_ADD);

    // What every scene program reads: the surroundings, and the clouds' noise and depth.
    const noise = p.clouds ? this.noiseTexture() : this.empty3D;
    this.bind(UNIT.radiance, gl.TEXTURE_2D, file?.radiance ?? this.blackEnvironment);
    this.bind(UNIT.blurred, gl.TEXTURE_2D, file?.blurred ?? this.blackEnvironment);
    this.bind(UNIT.noise, gl.TEXTURE_3D, noise);
    this.bind(UNIT.solidDepth, gl.TEXTURE_2D, this.blankDepth);
    const sceneSet = new Set<Program>();
    const use = (program: Program): void => {
      gl.useProgram(program.program);
      if (sceneSet.has(program)) return;
      sceneSet.add(program);
      setScene(program, p);
      if (program === this.programs.cloud) program.i("u_steps", Math.max(Math.round(this.options.cloudSteps), 1));
    };

    if (p.backdrop) {
      use(this.programs.backdrop);
      gl.depthFunc(gl.ALWAYS);
      gl.depthMask(false);
      gl.bindVertexArray(this.empty);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      gl.depthFunc(gl.LESS);
      gl.depthMask(true);
    }
    for (const item of p.solid) this.drawItem(item, false, use);
    if (p.clouds && p.clear.length > 0) {
      // The solid things' depth, one sample a pixel, for the clouds to stop at.
      const solid = this.solidDepth(t);
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, t.samples);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, t.solidFramebuffer);
      gl.blitFramebuffer(0, 0, t.width, t.height, 0, 0, t.width, t.height, gl.DEPTH_BUFFER_BIT, gl.NEAREST);
      gl.bindFramebuffer(gl.FRAMEBUFFER, t.samples);
      this.bind(UNIT.solidDepth, gl.TEXTURE_2D, solid);
    }
    for (const item of p.clear) this.drawItem(item, true, use);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.CULL_FACE);
    gl.disable(gl.BLEND);
    gl.depthMask(true);
    gl.frontFace(gl.CCW);
    this.bind(UNIT.solidDepth, gl.TEXTURE_2D, this.blankDepth);

    // Four samples to one.
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, t.samples);
    gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, t.lightFramebuffer);
    gl.blitFramebuffer(0, 0, t.width, t.height, 0, 0, t.width, t.height, gl.COLOR_BUFFER_BIT, gl.NEAREST);

    // The glow, then everything toned into the picture shown.
    gl.bindVertexArray(this.empty);
    const bloom = this.float ? p.bloom : 0;
    const post = (program: Program, framebuffer: WebGLFramebuffer, size: [number, number], textures: WebGLTexture[], step: [number, number], threshold = 0): void => {
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
      gl.viewport(0, 0, size[0], size[1]);
      gl.useProgram(program.program);
      textures.forEach((texture, unit) => this.bind(unit, gl.TEXTURE_2D, texture));
      program.f("u_step", step[0], step[1]);
      program.f("u_bloom", bloom);
      program.f("u_threshold", threshold);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    };
    const pixel = (size: [number, number]): [number, number] => [1 / size[0], 1 / size[1]];
    const full: [number, number] = [t.width, t.height];
    const bloomTargets = bloom > 0 ? this.bloomTargets(t) : null;
    if (bloomTargets) {
      const { near, wide, framebuffers: f, sizes } = bloomTargets;
      const [nearSize, , wideSize] = [sizes[0]!, sizes[1]!, sizes[2]!];
      post(this.programs.bright, f[0]!, nearSize, [t.light], pixel(full), 1);
      post(this.programs.blur, f[1]!, nearSize, [near[0]], [pixel(nearSize)[0], 0]);
      post(this.programs.blur, f[0]!, nearSize, [near[1]], [0, pixel(nearSize)[1]]);
      const half = pixel(nearSize);
      post(this.programs.bright, f[2]!, wideSize, [near[0]], [half[0] * 0.5, half[1] * 0.5]);
      post(this.programs.blur, f[3]!, wideSize, [wide[0]], [pixel(wideSize)[0], 0]);
      post(this.programs.blur, f[2]!, wideSize, [wide[1]], [0, pixel(wideSize)[1]]);
      post(this.programs.tone, t.outputFramebuffer, full, [t.light, near[0], wide[0]], [0, 0]);
    } else {
      post(this.programs.tone, t.outputFramebuffer, full, [t.light, this.black, this.black], [0, 0]);
    }
  }

  private drawItem(item: Item, over: boolean, use: (program: Program) => void): void {
    const gl = this.gl;
    const mesh = this.mesh(item.part.mesh);
    if (!mesh) return;
    const program = item.cloud ? this.programs.cloud : item.particles ? this.programs.particles : this.programs.scene;
    if (item.cloud && !this.assets.noise) return;
    use(program);
    if (over) {
      gl.enable(gl.BLEND);
      gl.depthMask(false);
      gl.depthFunc(item.cloud ? gl.ALWAYS : gl.LESS);
      if (item.cloud) {
        gl.enable(gl.CULL_FACE);
        gl.cullFace(gl.FRONT);
      } else if (item.part.isOpen) {
        gl.disable(gl.CULL_FACE);
      } else {
        gl.enable(gl.CULL_FACE);
        gl.cullFace(gl.BACK);
      }
    }
    const u = item.uniforms;
    program.m4("u_model", u.model);
    program.m4("u_normalMatrix", u.normal);
    program.v4("u_color", u.color);
    program.v4("u_material", u.material);
    program.v4("u_emission", u.emission);
    program.v4("u_surface", u.surface);
    program.v4("u_volume", u.volume);
    program.v4("u_maps", u.maps);
    program.f("u_posLow", ...mesh.mesh.low);
    program.f("u_posSize", ...mesh.mesh.size);
    program.f("u_uvLow", ...mesh.mesh.uvLow);
    program.f("u_uvSize", ...mesh.mesh.uvSize);
    if (item.particles) {
      const q = item.particles;
      program.v4("u_spread", q.spread);
      program.v4("u_velocity", q.velocity);
      program.v4("u_look", q.look);
      program.v4("u_timing", q.timing);
      program.m4("u_part", q.part);
      program.m4("u_partNormal", q.partNormal);
    }
    if (!item.cloud) {
      // Made (and so bound somewhere) before any is bound where it is read.
      const picture = (item.part.picture ? this.texture(item.part.picture, true) : null) ?? this.white;
      const bumps = (item.part.normalMap ? this.texture(item.part.normalMap, false) : null) ?? this.white;
      const arm = (item.part.armMap ? this.texture(item.part.armMap, false) : null) ?? this.white;
      this.bind(UNIT.picture, gl.TEXTURE_2D, picture);
      this.bind(UNIT.bumps, gl.TEXTURE_2D, bumps);
      this.bind(UNIT.arm, gl.TEXTURE_2D, arm);
    }
    gl.bindVertexArray(mesh.vao);
    if (item.count > 1 || item.particles) gl.drawElementsInstanced(gl.TRIANGLES, mesh.count, mesh.type, 0, item.count);
    else gl.drawElements(gl.TRIANGLES, mesh.count, mesh.type, 0);
  }

  private bind(unit: number, target: number, texture: WebGLTexture): void {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(target, texture);
  }

  // MARK: What is read

  private mesh(key: string): GPUMesh | null {
    const known = this.meshes.get(key);
    if (known) return known;
    const mesh = this.assets.meshes.get(key);
    if (!mesh) return null;
    const gl = this.gl;
    const vao = gl.createVertexArray()!;
    const vertices = gl.createBuffer()!;
    const indices = gl.createBuffer()!;
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, vertices);
    gl.bufferData(gl.ARRAY_BUFFER, mesh.vertices, gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.UNSIGNED_SHORT, true, MESH_STRIDE, 0);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(1, 3, gl.SHORT, true, MESH_STRIDE, 8);
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 2, gl.UNSIGNED_SHORT, true, MESH_STRIDE, 16);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indices);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, mesh.indices, gl.STATIC_DRAW);
    gl.bindVertexArray(null);
    const made = { vao, buffers: [vertices, indices], count: mesh.indices.length, type: mesh.indices instanceof Uint32Array ? gl.UNSIGNED_INT : gl.UNSIGNED_SHORT, mesh };
    this.meshes.set(key, made);
    return made;
  }

  /** A picture as a texture with its mips, repeating: color in sRGB, data as it is. */
  private texture(key: string, color: boolean): WebGLTexture | null {
    const id = `${color ? "c" : "d"}|${key}`;
    const known = this.textures.get(id);
    if (known !== undefined) return known;
    const picture = this.assets.pictures.get(key);
    if (!picture) {
      this.textures.set(id, null);
      return null;
    }
    const gl = this.gl;
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, gl.NONE);
    gl.texImage2D(gl.TEXTURE_2D, 0, color ? gl.SRGB8_ALPHA8 : gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, picture);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
    this.textures.set(id, texture);
    return texture;
  }

  private environmentFor(scene: SceneUse): GPUEnvironment | null {
    const raw = scene.values.environment;
    const name = raw && raw.type === "text" ? String(raw.value).trim() : "";
    if (this.environment?.name === name) return this.environment.gpu;
    const decoded = this.assets.environments.get(name);
    if (!decoded) return null;
    let gpu = this.environments.get(decoded);
    if (!gpu) {
      const gl = this.gl;
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
      const radiance = gl.createTexture()!;
      gl.bindTexture(gl.TEXTURE_2D, radiance);
      gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGB9_E5, decoded.width, decoded.height);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, decoded.width, decoded.height, gl.RGB, gl.UNSIGNED_INT_5_9_9_9_REV, decoded.radiance);
      // Round and round across, stopping at the poles.
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      const blurred = gl.createTexture()!;
      const first = decoded.levels[0]!;
      gl.bindTexture(gl.TEXTURE_2D, blurred);
      gl.texStorage2D(gl.TEXTURE_2D, decoded.levels.length, gl.RGB9_E5, first.width, first.height);
      decoded.levels.forEach((level, index) => {
        gl.texSubImage2D(gl.TEXTURE_2D, index, 0, 0, level.width, level.height, gl.RGB, gl.UNSIGNED_INT_5_9_9_9_REV, level.pixels);
      });
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, decoded.levels.length - 1);
      gpu = { radiance, blurred };
      this.environments.set(decoded, gpu);
    }
    this.environment = { name, gpu };
    return gpu;
  }

  private noiseTexture(): WebGLTexture {
    if (this.noise) return this.noise;
    const bytes = this.assets.noise;
    if (!bytes) return this.empty3D;
    const gl = this.gl;
    const size = this.assets.noiseSize;
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_3D, texture);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA8, size, size, size, 0, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_S, gl.REPEAT);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_T, gl.REPEAT);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_R, gl.REPEAT);
    this.noise = texture;
    return texture;
  }

  // MARK: Targets

  private plainTexture(width: number, height: number, internal: number): WebGLTexture {
    const gl = this.gl;
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texStorage2D(gl.TEXTURE_2D, 1, internal, width, height);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return texture;
  }

  private framebuffer(texture: WebGLTexture, attachment: number): WebGLFramebuffer {
    const gl = this.gl;
    const framebuffer = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, attachment, gl.TEXTURE_2D, texture, 0);
    return framebuffer;
  }

  private makeTargets(width: number, height: number): Targets {
    const gl = this.gl;
    const color = gl.createRenderbuffer()!;
    gl.bindRenderbuffer(gl.RENDERBUFFER, color);
    gl.renderbufferStorageMultisample(gl.RENDERBUFFER, this.samples, this.lightFormat, width, height);
    const depth = gl.createRenderbuffer()!;
    gl.bindRenderbuffer(gl.RENDERBUFFER, depth);
    gl.renderbufferStorageMultisample(gl.RENDERBUFFER, this.samples, gl.DEPTH_COMPONENT32F, width, height);
    gl.bindRenderbuffer(gl.RENDERBUFFER, null);
    const samples = gl.createFramebuffer()!;
    gl.bindFramebuffer(gl.FRAMEBUFFER, samples);
    gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, color);
    gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth);
    const light = this.plainTexture(width, height, this.lightFormat);
    const output = this.plainTexture(width, height, gl.RGBA8);
    return {
      width, height, samples, color, depth, light,
      lightFramebuffer: this.framebuffer(light, gl.COLOR_ATTACHMENT0),
      solidDepth: null, solidFramebuffer: null, bloom: null,
      output, outputFramebuffer: this.framebuffer(output, gl.COLOR_ATTACHMENT0),
    };
  }

  private solidDepth(t: Targets): WebGLTexture {
    if (t.solidDepth) return t.solidDepth;
    const gl = this.gl;
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.DEPTH_COMPONENT32F, t.width, t.height);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_COMPARE_MODE, gl.NONE);
    t.solidDepth = texture;
    t.solidFramebuffer = this.framebuffer(texture, gl.DEPTH_ATTACHMENT);
    return texture;
  }

  private bloomTargets(t: Targets): NonNullable<Targets["bloom"]> {
    if (t.bloom) return t.bloom;
    const near: Array<[number, number]> = [[Math.floor((t.width + 3) / 4), Math.floor((t.height + 3) / 4)]];
    const wide: [number, number] = [Math.floor((t.width + 7) / 8), Math.floor((t.height + 7) / 8)];
    const n0 = this.plainTexture(near[0]![0], near[0]![1], this.lightFormat);
    const n1 = this.plainTexture(near[0]![0], near[0]![1], this.lightFormat);
    const w0 = this.plainTexture(wide[0], wide[1], this.lightFormat);
    const w1 = this.plainTexture(wide[0], wide[1], this.lightFormat);
    const gl = this.gl;
    t.bloom = {
      near: [n0, n1],
      wide: [w0, w1],
      framebuffers: [n0, n1, w0, w1].map((x) => this.framebuffer(x, gl.COLOR_ATTACHMENT0)),
      sizes: [near[0]!, near[0]!, wide, wide],
    };
    return t.bloom;
  }

  private deleteTargets(t: Targets): void {
    const gl = this.gl;
    gl.deleteFramebuffer(t.samples);
    gl.deleteRenderbuffer(t.color);
    gl.deleteRenderbuffer(t.depth);
    gl.deleteTexture(t.light);
    gl.deleteFramebuffer(t.lightFramebuffer);
    if (t.solidDepth) gl.deleteTexture(t.solidDepth);
    if (t.solidFramebuffer) gl.deleteFramebuffer(t.solidFramebuffer);
    if (t.bloom) {
      for (const x of [...t.bloom.near, ...t.bloom.wide]) gl.deleteTexture(x);
      for (const f of t.bloom.framebuffers) gl.deleteFramebuffer(f);
    }
    gl.deleteTexture(t.output);
    gl.deleteFramebuffer(t.outputFramebuffer);
  }

  /** Views not drawn for five seconds give back their targets. */
  private forgetUnused(now: number): void {
    for (const [key, view] of this.views) {
      if (now - view.used > 5000) {
        if (view.targets) this.deleteTargets(view.targets);
        this.views.delete(key);
      }
    }
  }

  dispose(): void {
    const gl = this.gl;
    for (const view of this.views.values()) if (view.targets) this.deleteTargets(view.targets);
    this.views.clear();
    for (const mesh of this.meshes.values()) {
      gl.deleteVertexArray(mesh.vao);
      for (const b of mesh.buffers) gl.deleteBuffer(b);
    }
    this.meshes.clear();
    for (const texture of this.textures.values()) if (texture) gl.deleteTexture(texture);
    this.textures.clear();
    for (const e of this.environments.values()) {
      gl.deleteTexture(e.radiance);
      gl.deleteTexture(e.blurred);
    }
    this.environments.clear();
    if (this.noise) gl.deleteTexture(this.noise);
    for (const x of [this.white, this.black, this.blackEnvironment, this.empty3D, this.blankDepth]) gl.deleteTexture(x);
    gl.deleteVertexArray(this.empty);
    for (const program of Object.values(this.programs)) gl.deleteProgram(program.program);
  }
}

function setScene(program: Program, p: Plan): void {
  const s = p.scene;
  program.m4("u_viewProjection", s.viewProjection);
  program.m4("u_inverseViewProjection", s.inverseViewProjection);
  program.v4("u_camera", s.camera);
  program.v4("u_lightDirection", s.lightDirection);
  program.v4("u_lightColor", s.lightColor);
  program.v4("u_zenith", s.zenith);
  program.v4("u_horizon", s.horizon);
  program.v4("u_ground", s.ground);
  program.v4("u_lampDirection", s.lampDirection);
  program.v4("u_lampColor", s.lampColor);
  program.v4("u_settings", s.settings);
  program.v4("u_glowPlace", s.glowPlace);
  program.v4("u_glowColor", s.glowColor);
  program.v4("u_environment", s.environment);
}

// MARK: GL state

interface SavedState {
  drawFramebuffer: WebGLFramebuffer | null;
  readFramebuffer: WebGLFramebuffer | null;
  viewport: Int32Array;
  scissorTest: boolean;
  scissorBox: Int32Array;
  blend: boolean;
  blendSrcRGB: number;
  blendDstRGB: number;
  blendSrcAlpha: number;
  blendDstAlpha: number;
  blendEquationRGB: number;
  blendEquationAlpha: number;
  depthTest: boolean;
  depthMask: boolean;
  depthFunc: number;
  cullFace: boolean;
  cullFaceMode: number;
  frontFace: number;
  colorMask: boolean[];
  clearColor: Float32Array;
  program: WebGLProgram | null;
  vertexArray: WebGLVertexArrayObject | null;
  arrayBuffer: WebGLBuffer | null;
  renderbuffer: WebGLRenderbuffer | null;
  activeTexture: number;
  textures2D: Array<WebGLTexture | null>;
  textures3D: Array<WebGLTexture | null>;
  unpackAlignment: number;
  unpackFlipY: boolean;
  unpackPremultiply: boolean;
  unpackColorspace: number;
}

function saveState(gl: WebGL2RenderingContext): SavedState {
  const activeTexture = gl.getParameter(gl.ACTIVE_TEXTURE) as number;
  const textures2D: Array<WebGLTexture | null> = [];
  const textures3D: Array<WebGLTexture | null> = [];
  for (let unit = 0; unit < UNITS; unit++) {
    gl.activeTexture(gl.TEXTURE0 + unit);
    textures2D.push(gl.getParameter(gl.TEXTURE_BINDING_2D) as WebGLTexture | null);
    textures3D.push(gl.getParameter(gl.TEXTURE_BINDING_3D) as WebGLTexture | null);
  }
  gl.activeTexture(activeTexture);
  return {
    drawFramebuffer: gl.getParameter(gl.DRAW_FRAMEBUFFER_BINDING) as WebGLFramebuffer | null,
    readFramebuffer: gl.getParameter(gl.READ_FRAMEBUFFER_BINDING) as WebGLFramebuffer | null,
    viewport: gl.getParameter(gl.VIEWPORT) as Int32Array,
    scissorTest: gl.isEnabled(gl.SCISSOR_TEST),
    scissorBox: gl.getParameter(gl.SCISSOR_BOX) as Int32Array,
    blend: gl.isEnabled(gl.BLEND),
    blendSrcRGB: gl.getParameter(gl.BLEND_SRC_RGB) as number,
    blendDstRGB: gl.getParameter(gl.BLEND_DST_RGB) as number,
    blendSrcAlpha: gl.getParameter(gl.BLEND_SRC_ALPHA) as number,
    blendDstAlpha: gl.getParameter(gl.BLEND_DST_ALPHA) as number,
    blendEquationRGB: gl.getParameter(gl.BLEND_EQUATION_RGB) as number,
    blendEquationAlpha: gl.getParameter(gl.BLEND_EQUATION_ALPHA) as number,
    depthTest: gl.isEnabled(gl.DEPTH_TEST),
    depthMask: gl.getParameter(gl.DEPTH_WRITEMASK) as boolean,
    depthFunc: gl.getParameter(gl.DEPTH_FUNC) as number,
    cullFace: gl.isEnabled(gl.CULL_FACE),
    cullFaceMode: gl.getParameter(gl.CULL_FACE_MODE) as number,
    frontFace: gl.getParameter(gl.FRONT_FACE) as number,
    colorMask: gl.getParameter(gl.COLOR_WRITEMASK) as boolean[],
    clearColor: gl.getParameter(gl.COLOR_CLEAR_VALUE) as Float32Array,
    program: gl.getParameter(gl.CURRENT_PROGRAM) as WebGLProgram | null,
    vertexArray: gl.getParameter(gl.VERTEX_ARRAY_BINDING) as WebGLVertexArrayObject | null,
    arrayBuffer: gl.getParameter(gl.ARRAY_BUFFER_BINDING) as WebGLBuffer | null,
    renderbuffer: gl.getParameter(gl.RENDERBUFFER_BINDING) as WebGLRenderbuffer | null,
    activeTexture,
    textures2D,
    textures3D,
    unpackAlignment: gl.getParameter(gl.UNPACK_ALIGNMENT) as number,
    unpackFlipY: gl.getParameter(gl.UNPACK_FLIP_Y_WEBGL) as boolean,
    unpackPremultiply: gl.getParameter(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL) as boolean,
    unpackColorspace: gl.getParameter(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL) as number,
  };
}

function restoreState(gl: WebGL2RenderingContext, s: SavedState): void {
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, s.drawFramebuffer);
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, s.readFramebuffer);
  gl.viewport(s.viewport[0]!, s.viewport[1]!, s.viewport[2]!, s.viewport[3]!);
  if (s.scissorTest) gl.enable(gl.SCISSOR_TEST);
  else gl.disable(gl.SCISSOR_TEST);
  gl.scissor(s.scissorBox[0]!, s.scissorBox[1]!, s.scissorBox[2]!, s.scissorBox[3]!);
  if (s.blend) gl.enable(gl.BLEND);
  else gl.disable(gl.BLEND);
  gl.blendFuncSeparate(s.blendSrcRGB, s.blendDstRGB, s.blendSrcAlpha, s.blendDstAlpha);
  gl.blendEquationSeparate(s.blendEquationRGB, s.blendEquationAlpha);
  if (s.depthTest) gl.enable(gl.DEPTH_TEST);
  else gl.disable(gl.DEPTH_TEST);
  gl.depthMask(s.depthMask);
  gl.depthFunc(s.depthFunc);
  if (s.cullFace) gl.enable(gl.CULL_FACE);
  else gl.disable(gl.CULL_FACE);
  gl.cullFace(s.cullFaceMode);
  gl.frontFace(s.frontFace);
  gl.colorMask(s.colorMask[0]!, s.colorMask[1]!, s.colorMask[2]!, s.colorMask[3]!);
  gl.clearColor(s.clearColor[0]!, s.clearColor[1]!, s.clearColor[2]!, s.clearColor[3]!);
  gl.useProgram(s.program);
  gl.bindVertexArray(s.vertexArray);
  gl.bindBuffer(gl.ARRAY_BUFFER, s.arrayBuffer);
  gl.bindRenderbuffer(gl.RENDERBUFFER, s.renderbuffer);
  for (let unit = 0; unit < UNITS; unit++) {
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, s.textures2D[unit] ?? null);
    gl.bindTexture(gl.TEXTURE_3D, s.textures3D[unit] ?? null);
  }
  gl.activeTexture(s.activeTexture);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, s.unpackAlignment);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, s.unpackFlipY);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, s.unpackPremultiply);
  gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, s.unpackColorspace);
}
