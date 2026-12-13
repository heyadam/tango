// Shader views are written in Metal Shading Language (see `ShaderSource`). The web player
// draws them with WebGL 2, so every one is translated to GLSL ES 3.00 on the Mac when a
// prototype is exported. No tool does that for Metal, so this one is written for the dialect
// shader views use: `float4 shader(Frame frame, Inputs in)`, an optional `struct Inputs`,
// helper functions, structs and constants. It tokenizes and parses the source
// (`ShaderTranslatorSyntax.swift`), then walks the tree with every expression's type known
// (`ShaderTranslatorTypes.swift`), which is what lets it rename, rewrite calls and put in the
// conversions GLSL needs: GLSL has no implicit int to float conversion at all.
//
// THE CONTRACT WITH THE WEB RENDERER (also in `Web/SHADERS.md`)
//
// Draw: `ShaderTranslator.vertexShader` with `fragment`, linked as one program, no vertex
// attributes (a vertex array object with nothing enabled), `drawArrays(TRIANGLES, 0, 3)`:
// one triangle that covers the viewport. Viewport = the view's size in pixels.
//
// Fixed uniforms (what Metal's buffer 0 and textures 0 and 1 carry):
//   uniform vec2  u_size;     the view's size in points (CSS pixels), not device pixels
//   uniform float u_time;     seconds the prototype has run (`ResolvedShader.time`)
//   uniform float u_scale;    device pixels per point: drawn pixel width / u_size.x
//   uniform float u_margin;   how far, in points, the behind picture reaches past the view
//                             on every side (`LayerRenderer.behindMargin`, 32); 0 without one
//   uniform sampler2D u_content;  texture unit 0: the views inside, drawn at the view's pixel size
//   uniform sampler2D u_behind;   texture unit 1: what is behind, (size + 2 * margin) points
// Inputs: one uniform per member of `Inputs`, named `u_in_<member>` (`Output.uniforms`):
//   float -> uniform1f, int -> uniform1i (whole), bool -> uniform1i(0 or 1),
//   float2 -> uniform2f(x, y), float3 -> uniform3f(r, g, b), float4 -> uniform4f(r, g, b, a),
//   each value `ShaderSource.value(of:stored:driven:)`, as `ShaderSurface.write` writes it.
//
// Coordinates: `frame.position` is in points from the top left, y down; `frame.uv` 0 to 1,
// y down. The vertex shader sends uv (0, 0) to clip space (-1, 1), the top left of the
// framebuffer as WebGL shows it on a canvas, so drawing to the canvas needs no flip.
// Textures are read the GL way up: row 0 of the texture data is the BOTTOM of the picture.
// That is what a framebuffer WebGL drew into holds; an image, canvas or video uploaded with
// texImage2D needs `UNPACK_FLIP_Y_WEBGL = true`. `content()` and `behind()` then read
// (uv.x, 1 - uv.y), as Metal's prelude does with its CARenderer picture.
//
// Texture setup: RGBA8, premultiplied alpha (`UNPACK_PREMULTIPLY_ALPHA_WEBGL = true` for an
// upload), LINEAR min and mag filter, no mipmaps, CLAMP_TO_EDGE on both axes, for both
// textures. Metal reads content with clamp-to-zero; WebGL 2 has no border color, so the
// translated `content()` multiplies by the share of the bilinear footprint inside the
// picture, which is exactly what clamp-to-zero gives. When there is no behind picture
// (the shader does not read it, or is inside another shader view) bind a 1 x 1 transparent
// texture to unit 1: WebGL reads an unbound texture as opaque black, Metal reads clear.
//
// Output: premultiplied, clamped: alpha = clamp(color.a), rgb = clamp(color.rgb) * alpha,
// to `out vec4 fragColor`. Composite it with premultiplied blending (ONE, ONE_MINUS_SRC_ALPHA)
// or on a canvas made with `premultipliedAlpha: true`. Colors are not converted between
// spaces: the numbers are sRGB-encoded both on the Mac and here.

import PaperModel

public enum ShaderTranslator {
    public struct Uniform: Sendable, Hashable {
        /// The GLSL uniform: `u_in_<input>`.
        public var name: String
        /// The member of `Inputs`, which is the key in `ShaderUse.inputs`.
        public var input: String
        public var kind: ShaderSource.Kind
        public var defaultValue: Value
        /// The id of the port on the view's patch (`shader.<input>`).
        public var port: String { ShaderUse.portID(input) }
    }

    public struct Output: Sendable, Hashable {
        /// A complete GLSL ES 3.00 fragment shader, starting `#version 300 es`.
        public var fragment: String
        /// The members of `Inputs`, in order, as uniforms.
        public var uniforms: [Uniform]
        /// Whether it calls `content()`: the views inside have to be drawn into `u_content`.
        public var readsContent: Bool
        /// Whether it calls `behind()` (`ShaderSource.Interface.readsBehind`).
        public var readsBehind: Bool
        /// Whether it reads the time and so wants a frame every tick (`ShaderSource.Interface.animates`).
        public var animates: Bool
    }

    /// Why a shader cannot be translated. `line` is the line in the person's own source.
    public struct Problem: Error, Sendable, Hashable, CustomStringConvertible {
        public var line: Int
        public var message: String
        public init(line: Int, message: String) {
            self.line = line
            self.message = message
        }
        /// "Line 12: Templates are not supported in the web preview."
        public var description: String { "Line \(line): \(message)" }
    }

    /// The fixed uniforms, the varying and the output, which the renderer and the
    /// translated source share. A name a shader uses for its own is renamed.
    public enum Names {
        public static let size = "u_size"
        public static let time = "u_time"
        public static let scale = "u_scale"
        public static let margin = "u_margin"
        public static let content = "u_content"
        public static let behind = "u_behind"
        public static let contentUnit = 0
        public static let behindUnit = 1
        public static let inputPrefix = "u_in_"
        public static let uv = "v_uv"
        public static let output = "fragColor"
        static let all: Set<String> = [size, time, scale, margin, content, behind, uv, output]
    }

    public static func translate(_ metalSource: String) -> Result<Output, Problem> {
        let interface = ShaderSource.interface(of: metalSource)
        if let error = interface.error {
            return .failure(Problem(line: line(of: "struct Inputs", in: metalSource) ?? 1, message: error))
        }
        // A texture input (`texture atlas;`) is a picture the Mac's renderer binds: the page
        // has no slot for one yet, so the shader is not drawn there, and Share says why.
        if let texture = interface.uniforms.first(where: { $0.kind == .texture }) {
            return .failure(Problem(
                line: line(of: "texture \(texture.name)", in: metalSource) ?? line(of: "struct Inputs", in: metalSource) ?? 1,
                message: "Texture inputs (\(texture.name)) are not drawn on the web yet."
            ))
        }
        do throws(Problem) {
            var lexer = Lexer(interface.compilable)
            let tokens = try lexer.run()
            var parser = Parser(tokens)
            let items = try parser.program()
            var emitter = Emitter(interface: interface)
            let fragment = try emitter.emit(items)
            return .success(Output(
                fragment: fragment,
                uniforms: interface.uniforms.map {
                    Uniform(name: Names.inputPrefix + $0.name, input: $0.name, kind: $0.kind, defaultValue: $0.defaultValue)
                },
                readsContent: emitter.readsContent,
                readsBehind: interface.readsBehind,
                animates: interface.animates
            ))
        } catch {
            return .failure(error)
        }
    }

    /// The vertex shader every translated fragment shader is linked with: one triangle over
    /// the viewport, from `gl_VertexID`, with no attributes. It hands on uv, (0, 0) at the
    /// top left, as Metal's `paper_vertex` does.
    public static let vertexShader = """
    #version 300 es
    precision highp float;
    out vec2 v_uv;
    void main() {
        vec2 corner = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
        v_uv = corner;
        gl_Position = vec4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    }

    """

    /// What every fragment shader starts with: what Metal's `ShaderCompiler.prelude` gives
    /// a shader, in GLSL.
    static let prelude = """
    #version 300 es
    precision highp float;
    precision highp int;
    precision highp sampler2D;

    uniform vec2 u_size;
    uniform float u_time;
    uniform float u_scale;
    uniform float u_margin;
    uniform sampler2D u_content;
    uniform sampler2D u_behind;
    in vec2 v_uv;
    out vec4 fragColor;

    struct Frame {
        vec2 position;
        vec2 size;
        vec2 uv;
        float time;
        float scale;
    };

    vec4 tango_unpremultiply(vec4 color) {
        return color.a > 0.0 ? vec4(color.rgb / color.a, color.a) : vec4(0.0);
    }

    // The views inside, at a point in the view's own coordinates. Metal samples them
    // linearly with clamp-to-zero; here the texture clamps to its edge, and the share of the
    // bilinear footprint that lies inside the picture scales it, which is the same thing.
    vec4 tango_content(Frame frame, vec2 point) {
        vec2 uv = point / max(frame.size, vec2(0.0001));
        vec2 st = vec2(uv.x, 1.0 - uv.y);
        vec2 texels = vec2(textureSize(u_content, 0));
        vec2 inside = clamp(min(st, 1.0 - st) * texels + 0.5, 0.0, 1.0);
        return tango_unpremultiply(texture(u_content, st) * (inside.x * inside.y));
    }

    // What is drawn behind the view, at a point in the view's own coordinates, up to
    // u_margin points outside it. Clamped to the edge, as Metal's is.
    vec4 tango_behind(Frame frame, vec2 point) {
        vec2 whole = frame.size + vec2(u_margin * 2.0);
        vec2 uv = (point + vec2(u_margin)) / max(whole, vec2(0.0001));
        return tango_unpremultiply(texture(u_behind, vec2(uv.x, 1.0 - uv.y)));
    }

    """

    /// A function of Metal's that GLSL has with other results, written out for one type.
    static func helper(_ name: String, type: String) -> String {
        switch name {
        // The remainder truncated toward zero, which GLSL's `mod` is not.
        case "tango_fmod": return "\(type) tango_fmod(\(type) x, \(type) y) { return x - y * trunc(x / y); }\n"
        // Halves away from zero.
        case "tango_round": return "\(type) tango_round(\(type) x) { return sign(x) * floor(abs(x) + 0.5); }\n"
        // Hermite between the edges, whichever way round they are.
        case "tango_smoothstep":
            return "\(type) tango_smoothstep(\(type) a, \(type) b, \(type) x) { \(type) t = clamp((x - a) / (b - a), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }\n"
        default: return ""
        }
    }

    private static func line(of text: String, in source: String) -> Int? {
        var line = 1
        var rest = Substring(source)
        while !rest.isEmpty {
            if rest.hasPrefix(text) { return line }
            if let first = rest.first, Lexer.endsLine(first) { line += 1 }
            rest = rest.dropFirst()
        }
        return nil
    }

    // MARK: Names

    /// Types a shader view cannot use: it reads pictures through `content` and `behind`.
    static let textureTypeNames: Set<String> = [
        "texture1d", "texture1d_array", "texture2d", "texture2d_array", "texture2d_ms", "texture2d_ms_array",
        "texture3d", "texturecube", "texturecube_array", "texture_buffer", "depth2d", "depth2d_array",
        "depth2d_ms", "depth2d_ms_array", "depthcube", "depthcube_array", "sampler", "acceleration_structure",
        "intersection_function_table", "visible_function_table", "imageblock",
    ]

    /// Words GLSL ES 3.00 keeps for itself: keywords, reserved words, and WebGL's own.
    static let glslReserved: Set<String> = [
        "const", "uniform", "layout", "centroid", "flat", "smooth", "break", "continue", "do", "for", "while",
        "switch", "case", "default", "if", "else", "in", "out", "inout", "float", "int", "void", "bool", "true",
        "false", "invariant", "discard", "return", "mat2", "mat3", "mat4", "mat2x2", "mat2x3", "mat2x4", "mat3x2",
        "mat3x3", "mat3x4", "mat4x2", "mat4x3", "mat4x4", "vec2", "vec3", "vec4", "ivec2", "ivec3", "ivec4", "bvec2",
        "bvec3", "bvec4", "uint", "uvec2", "uvec3", "uvec4", "lowp", "mediump", "highp", "precision", "sampler2D",
        "sampler3D", "samplerCube", "sampler2DShadow", "samplerCubeShadow", "sampler2DArray", "sampler2DArrayShadow",
        "isampler2D", "isampler3D", "isamplerCube", "isampler2DArray", "usampler2D", "usampler3D", "usamplerCube",
        "usampler2DArray", "struct",
        "attribute", "varying", "coherent", "volatile", "restrict", "readonly", "writeonly", "resource", "atomic_uint",
        "noperspective", "patch", "sample", "subroutine", "common", "partition", "active", "asm", "class", "union",
        "enum", "typedef", "template", "this", "goto", "inline", "noinline", "public", "static", "extern", "external",
        "interface", "long", "short", "double", "half", "fixed", "unsigned", "superp", "input", "output", "hvec2",
        "hvec3", "hvec4", "dvec2", "dvec3", "dvec4", "fvec2", "fvec3", "fvec4", "sampler3DRect", "filter", "image1D",
        "image2D", "image3D", "imageCube", "iimage1D", "iimage2D", "iimage3D", "iimageCube", "uimage1D", "uimage2D",
        "uimage3D", "uimageCube", "image1DArray", "image2DArray", "iimage1DArray", "iimage2DArray", "uimage1DArray",
        "uimage2DArray", "imageBuffer", "iimageBuffer", "uimageBuffer", "sampler1D", "sampler1DShadow", "sampler1DArray",
        "sampler1DArrayShadow", "isampler1D", "isampler1DArray", "usampler1D", "usampler1DArray", "sampler2DRect",
        "sampler2DRectShadow", "isampler2DRect", "usampler2DRect", "samplerBuffer", "isamplerBuffer", "usamplerBuffer",
        "sampler2DMS", "isampler2DMS", "usampler2DMS", "sampler2DMSArray", "isampler2DMSArray", "usampler2DMSArray",
        "sizeof", "cast", "namespace", "using", "buffer", "shared", "precise",
    ]

    /// GLSL ES 3.00's built-in functions, which a shader cannot define or overload.
    static let glslBuiltins: Set<String> = [
        "radians", "degrees", "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "asinh", "acosh",
        "atanh", "pow", "exp", "log", "exp2", "log2", "sqrt", "inversesqrt", "abs", "sign", "floor", "trunc", "round",
        "roundEven", "ceil", "fract", "mod", "modf", "min", "max", "clamp", "mix", "step", "smoothstep", "isnan",
        "isinf", "floatBitsToInt", "floatBitsToUint", "intBitsToFloat", "uintBitsToFloat", "packSnorm2x16",
        "unpackSnorm2x16", "packUnorm2x16", "unpackUnorm2x16", "packHalf2x16", "unpackHalf2x16", "length", "distance",
        "dot", "cross", "normalize", "faceforward", "reflect", "refract", "matrixCompMult", "outerProduct", "transpose",
        "determinant", "inverse", "lessThan", "lessThanEqual", "greaterThan", "greaterThanEqual", "equal", "notEqual",
        "any", "all", "not", "textureSize", "texture", "textureProj", "textureLod", "textureOffset", "texelFetch",
        "texelFetchOffset", "textureProjOffset", "textureLodOffset", "textureProjLod", "textureProjLodOffset",
        "textureGrad", "textureGradOffset", "textureProjGrad", "textureProjGradOffset", "dFdx", "dFdy", "fwidth",
        "main",
    ]

    /// A name of the shader's own as GLSL can have it: the same, unless GLSL keeps it or
    /// the translation uses it, when it gets a prefix no name of the shader's has.
    static func glslName(_ name: String) -> String {
        let taken = glslReserved.contains(name) || glslBuiltins.contains(name) || Names.all.contains(name)
            || name.hasPrefix("gl_") || name.hasPrefix("tango_") || name.hasPrefix("webgl_") || name.hasPrefix("_webgl")
            || name.hasPrefix(Names.inputPrefix) || name.contains("__")
        guard taken else { return name }
        // Two underscores in a row are GLSL's too.
        var result = ""
        for character in "tango_r_" + name {
            if character == "_", result.last == "_" { result.append("0") } else { result.append(character) }
        }
        return result
    }
}
