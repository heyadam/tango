// Compiling programs and setting their uniforms by name.

export class GLProgramError extends Error {}

export type UniformValue = number | boolean | readonly number[] | Float32Array;

export class Program {
  readonly program: WebGLProgram;
  private readonly gl: WebGL2RenderingContext;
  private readonly locations = new Map<string, WebGLUniformLocation | null>();
  private readonly types = new Map<string, number>();
  readonly unitLocation: number;

  constructor(gl: WebGL2RenderingContext, vertex: string, fragment: string) {
    this.gl = gl;
    const program = gl.createProgram();
    if (!program) throw new GLProgramError("could not create a program");
    const vs = compile(gl, gl.VERTEX_SHADER, vertex);
    const fs = compile(gl, gl.FRAGMENT_SHADER, fragment);
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);
    gl.bindAttribLocation(program, 0, "a_unit");
    gl.linkProgram(program);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      const log = gl.getProgramInfoLog(program) ?? "";
      gl.deleteProgram(program);
      throw new GLProgramError(`link failed: ${log}`);
    }
    this.program = program;
    this.unitLocation = 0;
    const count = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS) as number;
    for (let i = 0; i < count; i++) {
      const info = gl.getActiveUniform(program, i);
      if (info) this.types.set(info.name.replace(/\[0\]$/, ""), info.type);
    }
  }

  has(name: string): boolean {
    return this.types.has(name);
  }

  private location(name: string): WebGLUniformLocation | null {
    let location = this.locations.get(name);
    if (location === undefined) {
      location = this.gl.getUniformLocation(this.program, name);
      this.locations.set(name, location);
    }
    return location;
  }

  /** Sets a uniform the program declares; one it does not is ignored, so callers can
   * set a common set on every program. */
  set(name: string, value: UniformValue): void {
    const type = this.types.get(name);
    if (type === undefined) return;
    const gl = this.gl;
    const at = this.location(name);
    if (at === null) return;
    const v = typeof value === "boolean" ? (value ? 1 : 0) : value;
    switch (type) {
      case gl.FLOAT:
        gl.uniform1f(at, typeof v === "number" ? v : (v[0] ?? 0));
        break;
      case gl.INT:
      case gl.BOOL:
      case gl.SAMPLER_2D:
        gl.uniform1i(at, typeof v === "number" ? v : (v[0] ?? 0));
        break;
      case gl.FLOAT_VEC2:
        if (typeof v !== "number") gl.uniform2f(at, v[0] ?? 0, v[1] ?? 0);
        break;
      case gl.FLOAT_VEC3:
        if (typeof v !== "number") gl.uniform3f(at, v[0] ?? 0, v[1] ?? 0, v[2] ?? 0);
        break;
      case gl.FLOAT_VEC4:
        if (typeof v !== "number") gl.uniform4f(at, v[0] ?? 0, v[1] ?? 0, v[2] ?? 0, v[3] ?? 0);
        break;
      case gl.FLOAT_MAT3:
        if (typeof v !== "number") gl.uniformMatrix3fv(at, false, v instanceof Float32Array ? v : new Float32Array(v));
        break;
    }
  }

  dispose(): void {
    this.gl.deleteProgram(this.program);
  }
}

function compile(gl: WebGL2RenderingContext, type: number, source: string): WebGLShader {
  const shader = gl.createShader(type);
  if (!shader) throw new GLProgramError("could not create a shader");
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
    const log = gl.getShaderInfoLog(shader) ?? "";
    gl.deleteShader(shader);
    throw new GLProgramError(`${type === gl.VERTEX_SHADER ? "vertex" : "fragment"} shader: ${log}`);
  }
  return shader;
}
