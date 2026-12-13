// Shader views: the page's translations of their Metal sources (Web/SHADERS.md), compiled
// once per source. A source with no translation, or one that does not compile, is
// remembered as failing, and its view is drawn as a plain view, as the Mac does.

import type { ShaderValue } from "../frame.ts";
import type { Painter } from "../gl/painter.ts";
import { Program } from "../gl/program.ts";
import type { RenderTarget } from "../gl/targets.ts";
import type { ShaderProgramProvider, ShaderTranslation, ShaderUniform } from "../providers.ts";

/** `ShaderTranslator.vertexShader`: one triangle over the viewport, uv (0, 0) top left. */
export const SHADER_VERTEX = `#version 300 es
precision highp float;
out vec2 v_uv;
void main() {
    vec2 corner = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    v_uv = corner;
    gl_Position = vec4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
}
`;

export interface ShaderProgram {
  program: Program;
  translation: ShaderTranslation;
}

export interface ShaderRun {
  /** The view's size in points and the pixels drawn. */
  size: readonly [number, number];
  pixels: readonly [number, number];
  content: RenderTarget | null;
  behind: RenderTarget | null;
  /** How far the behind picture reaches past the view, in points; 0 without one. */
  margin: number;
  time: number;
  values: ReadonlyArray<{ name: string; value: ShaderValue }>;
}

export class ShaderViews {
  private readonly gl: WebGL2RenderingContext;
  private readonly programs = new Map<string, ShaderProgram>();
  private readonly failures = new Map<string, string>();
  /** WebGL reads a missing texture as opaque black; the Mac reads clear. */
  private readonly clear: WebGLTexture;
  private static readonly most = 64;

  constructor(gl: WebGL2RenderingContext) {
    this.gl = gl;
    const clear = gl.createTexture();
    if (!clear) throw new Error("could not create a texture");
    gl.bindTexture(gl.TEXTURE_2D, clear);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4));
    this.clear = clear;
  }

  /** Why a source has no program, for the page to show. */
  failure(source: string): string | undefined {
    return this.failures.get(source);
  }

  program(source: string, provider: ShaderProgramProvider | undefined): ShaderProgram | null {
    const known = this.programs.get(source);
    if (known) return known;
    if (!provider || this.failures.has(source)) return null;
    let translation: ShaderTranslation | null = null;
    try {
      translation = provider(source);
      if (!translation) throw new Error("no translation for this source");
      const made = { program: new Program(this.gl, translation.vertex ?? SHADER_VERTEX, translation.fragment), translation };
      if (this.programs.size >= ShaderViews.most) {
        const oldest = this.programs.keys().next().value as string;
        this.programs.get(oldest)?.program.dispose();
        this.programs.delete(oldest);
      }
      this.programs.set(source, made);
      return made;
    } catch (error) {
      this.failures.set(source, error instanceof Error ? error.message : String(error));
      return null;
    }
  }

  /** Draws the program into the bound target (row 0 at the bottom), `pixels` in size. */
  run(painter: Painter, shader: ShaderProgram, run: ShaderRun): void {
    const gl = this.gl;
    painter.drawFullscreen(shader.program, run.pixels[0], run.pixels[1], (p) => {
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, run.content?.texture ?? this.clear);
      p.set("u_content", 0);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, run.behind?.texture ?? this.clear);
      p.set("u_behind", 1);
      gl.activeTexture(gl.TEXTURE0);
      p.set("u_size", run.size);
      p.set("u_time", Number.isFinite(run.time) ? run.time : 0);
      p.set("u_scale", run.pixels[0] / Math.max(run.size[0], 1e-4));
      p.set("u_margin", run.behind ? run.margin : 0);
      for (const uniform of shader.translation.uniforms) {
        const value = run.values.find((v) => v.name === uniform.input)?.value;
        p.set(uniform.name, uniformValue(uniform, value));
      }
    });
  }

  dispose(): void {
    for (const shader of this.programs.values()) shader.program.dispose();
    this.programs.clear();
    this.failures.clear();
    this.gl.deleteTexture(this.clear);
  }
}

function numbers(value: unknown): number[] {
  if (typeof value === "number") return [value];
  if (typeof value === "boolean") return [value ? 1 : 0];
  if (Array.isArray(value)) return value.map((v) => (typeof v === "number" ? v : 0));
  if (value && typeof value === "object") {
    const o = value as Record<string, unknown>;
    for (const key of ["number", "bool", "color", "point", "size", "value"]) if (key in o) return numbers(o[key]);
    if ("red" in o) return [o["red"], o["green"], o["blue"], o["alpha"] ?? 1].map((v) => (typeof v === "number" ? v : 0));
    if ("x" in o) return [o["x"], o["y"]].map((v) => (typeof v === "number" ? v : 0));
    if ("width" in o) return [o["width"], o["height"]].map((v) => (typeof v === "number" ? v : 0));
  }
  return [];
}

/** The numbers a uniform is set to, as `ShaderSurface.write` writes Metal's buffer. */
export function uniformValue(uniform: ShaderUniform, value: ShaderValue | undefined): number | number[] {
  const given = value ? numbers(value.value) : numbers(uniform.defaultValue);
  const n = (i: number, fallback = 0): number => {
    const v = given[i];
    return v !== undefined && Number.isFinite(v) ? v : fallback;
  };
  switch (uniform.kind) {
    case "float":
      return n(0);
    case "int":
      return Math.max(Math.min(Math.trunc(n(0)), 2147483647), -2147483648);
    case "bool":
      return n(0) !== 0 ? 1 : 0;
    case "float2":
      return [n(0), n(1)];
    case "float3":
      return [n(0), n(1), n(2)];
    case "float4":
      return [n(0), n(1), n(2), n(3, 1)];
  }
}
