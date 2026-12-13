import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
@testable import PaperFixtures

/// Every shader that ships, and every one the tests write, translated to GLSL ES 3.00 for the
/// web player (`ShaderTranslator`).
///
/// That the GLSL compiles is checked in a real WebGL 2 context: write the corpus out with
///
///     TANGO_DUMP_SHADERS=/tmp/shaders swift test --filter ShaderTranslatorTests
///     node Web/tools/check-shaders.mjs /tmp/shaders
///
/// which compiles and links each `.frag` with `tango.vert` in headless Chrome.
@Suite struct ShaderTranslatorTests {
    // MARK: The corpus

    struct Entry: Sendable {
        var name: String
        var source: String
        /// Whether it ships (an example, the shelf, a fixture, an agent's recipe), rather
        /// than being written in a test.
        var ships: Bool
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let corpus: [Entry] = {
        var entries: [Entry] = []
        var seen: Set<String> = []
        func add(_ name: String, _ source: String, ships: Bool) {
            guard seen.insert(source).inserted else { return }
            var unique = name.map { $0.isLetter || $0.isNumber ? $0 : "_" }.reduce(into: "") { $0.append($1) }
            if entries.contains(where: { $0.name == unique }) { unique += "_\(entries.count)" }
            entries.append(Entry(name: unique, source: source, ships: ships))
        }
        add("Glass", SystemStyle.glassShader, ships: true)
        add("Fixture_Aurora", Fixtures.auroraSource, ships: true)
        add("Fixture_Lens", Fixtures.lensSource, ships: true)

        let examples = root.appendingPathComponent("Sources/PaperGallery/Examples")
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: examples.path))?.sorted() ?? []
        for folder in folders where folder.hasSuffix(".tango") {
            let file = examples.appendingPathComponent(folder).appendingPathComponent("document.json")
            guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            for (layer, source) in shaders(in: json) { add("\(folder.dropLast(6))_\(layer)", source, ships: true) }
        }
        for reference in ReferenceCase.all {
            guard let data = try? JSONEncoder().encode(reference.make()), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            for (layer, source) in shaders(in: json) { add("Reference_\(reference.id)_\(layer)", source, ships: true) }
        }
        for (index, source) in literals(in: root.appendingPathComponent("Sources/PaperEditor/AssistantPrompt.swift")).enumerated() {
            add("Recipe_\(index)", source, ships: true)
        }
        let tests = root.appendingPathComponent("Tests")
        let files = FileManager.default.enumerator(atPath: tests.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted() ?? []
        for file in files where !file.hasSuffix("ShaderTranslatorTests.swift") {
            let name = (file as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")
            for (index, source) in literals(in: tests.appendingPathComponent(file)).enumerated() {
                add("Test_\(name)_\(index)", source, ships: false)
            }
        }
        return entries
    }()

    /// Every `shader.source` in a document's JSON, with the name of its view.
    static func shaders(in json: Any) -> [(String, String)] {
        var found: [(String, String)] = []
        func walk(_ value: Any) {
            if let list = value as? [Any] {
                list.forEach(walk)
            } else if let object = value as? [String: Any] {
                if let shader = object["shader"] as? [String: Any], let source = shader["source"] as? String {
                    found.append(((object["name"] as? String) ?? "View", source))
                }
                for key in object.keys.sorted() { walk(object[key]!) }
            }
        }
        walk(json)
        return found
    }

    /// The multi-line string literals in a Swift file that hold a shader, as the program
    /// sees them. Those with interpolation are left out.
    static func literals(in file: URL) -> [String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let lines = text.components(separatedBy: "\n")
        var result: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard let open = line.range(of: "\"\"\""), line[open.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else {
                index += 1
                continue
            }
            let raw = line[..<open.lowerBound].hasSuffix("#")
            var body: [String] = []
            var end = index + 1
            while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("\"\"\"") {
                body.append(lines[end])
                end += 1
            }
            guard end < lines.count else { break }
            let indent = lines[end].prefix(while: { $0 == " " }).count
            index = end + 1
            var source = body.map { String($0.dropFirst(min(indent, $0.prefix(while: { $0 == " " }).count))) }.joined(separator: "\n")
            guard source.contains("float4 shader("), raw || !source.contains("\\(") else { continue }
            if !raw { source = unescape(source.replacingOccurrences(of: "\\\n", with: "")) }
            // An agent's operations, as JSON: the shaders in them.
            if let data = source.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) {
                result += strings(named: "shader", in: json)
                continue
            }
            result.append(source)
        }
        // And the shaders written on one line, in quotes.
        for line in lines {
            var rest = Substring(line)
            while let open = rest.firstIndex(of: "\"") {
                var end = rest.index(after: open)
                var escaping = false
                while end < rest.endIndex, escaping || rest[end] != "\"" {
                    escaping = !escaping && rest[end] == "\\"
                    end = rest.index(after: end)
                }
                guard end < rest.endIndex else { break }
                let literal = String(rest[rest.index(after: open)..<end])
                rest = rest[rest.index(after: end)...]
                if literal.contains("float4 shader("), !literal.contains("\\(") { result.append(unescape(literal)) }
            }
        }
        return result
    }

    static func unescape(_ text: String) -> String {
        var unescaped = ""
        var escaping = false
        for character in text {
            if escaping {
                switch character {
                case "n": unescaped.append("\n")
                case "t": unescaped.append("\t")
                case "r": unescaped.append("\r")
                default: unescaped.append(character)
                }
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                unescaped.append(character)
            }
        }
        return unescaped
    }

    static func strings(named key: String, in json: Any) -> [String] {
        if let list = json as? [Any] { return list.flatMap { strings(named: key, in: $0) } }
        guard let object = json as? [String: Any] else { return [] }
        var found: [String] = []
        if let value = object[key] as? String { found.append(value) }
        for name in object.keys.sorted() { found += strings(named: key, in: object[name]!) }
        return found
    }

    /// Shaders written in tests that Metal itself refuses, on purpose, to test the error
    /// they give (checked with `xcrun metal` and the app's prelude). Each is refused here too.
    static func refusedOnPurpose(_ source: String) -> Bool {
        ["return nothing;", "return vec4(1.0);", "float4 shader(Frame frame) {"].contains(where: source.contains)
            || !source.contains("{")
    }

    /// A shader with a `texture` input, which the page has no pictures to give: it is
    /// refused with a line that says so, and Share lists it, rather than drawn wrong.
    private static func readsTextures(_ source: String) -> Bool {
        ShaderSource.interface(of: source).uniforms.contains { $0.kind == .texture }
    }

    private static func expectTexturesRefused(_ entry: Entry) {
        switch ShaderTranslator.translate(entry.source) {
        case .success: Issue.record("\(entry.name) reads a texture input, but translated")
        case .failure(let problem): #expect(problem.message.contains("Texture inputs"), "\(entry.name): \(problem)")
        }
    }

    @Test func theCorpusIsWhole() {
        let shipped = Self.corpus.filter(\.ships)
        #expect(shipped.count >= 20, "only \(shipped.count) shipped shaders found")
        #expect(shipped.contains { $0.name.hasPrefix("WeatherScene_") })
        #expect(shipped.contains { $0.name.hasPrefix("Recipe_") })
        #expect(shipped.contains { $0.name.hasPrefix("Reference_") })
    }

    @Test func everyShippedShaderTranslates() {
        for entry in Self.corpus where entry.ships {
            if Self.readsTextures(entry.source) {
                Self.expectTexturesRefused(entry)
                continue
            }
            switch ShaderTranslator.translate(entry.source) {
            case .success(let output):
                #expect(output.fragment.hasPrefix("#version 300 es"), "\(entry.name)")
            case .failure(let problem):
                Issue.record("\(entry.name): \(problem)")
            }
        }
    }

    @Test func everyTestShaderThatMetalTakesTranslates() {
        for entry in Self.corpus where !entry.ships {
            let interface = ShaderSource.interface(of: entry.source)
            guard interface.error == nil else { continue }
            if Self.readsTextures(entry.source) {
                Self.expectTexturesRefused(entry)
                continue
            }
            let result = ShaderTranslator.translate(entry.source)
            if Self.refusedOnPurpose(entry.source) {
                if case .success = result { Issue.record("\(entry.name) is broken on purpose, but translated:\n\(entry.source)") }
            } else if case .failure(let problem) = result {
                Issue.record("\(entry.name): \(problem)\n\(entry.source)")
            }
        }
    }

    @Test func uniformsAreTheInputs() {
        for entry in Self.corpus {
            guard case .success(let output) = ShaderTranslator.translate(entry.source) else { continue }
            let interface = ShaderSource.interface(of: entry.source)
            #expect(output.uniforms.map(\.input) == interface.uniforms.map(\.name), "\(entry.name)")
            #expect(output.uniforms.map(\.kind) == interface.uniforms.map(\.kind), "\(entry.name)")
            #expect(output.uniforms.map(\.defaultValue) == interface.uniforms.map(\.defaultValue), "\(entry.name)")
            #expect(output.uniforms.map(\.port) == interface.ports.map(\.id), "\(entry.name)")
            #expect(output.uniforms.allSatisfy { $0.name == "u_in_" + $0.input }, "\(entry.name)")
            for uniform in output.uniforms {
                #expect(output.fragment.contains(" \(uniform.name);"), "\(entry.name): \(uniform.name) is not declared")
            }
            #expect(output.readsBehind == interface.readsBehind, "\(entry.name)")
            #expect(output.animates == interface.animates, "\(entry.name)")
        }
    }

    /// Writes the corpus as `.frag` files (and the Metal beside them) for
    /// `Web/tools/check-shaders.mjs`, when `TANGO_DUMP_SHADERS` names a folder.
    @Test func dumpTheCorpus() throws {
        guard let folder = ProcessInfo.processInfo.environment["TANGO_DUMP_SHADERS"], !folder.isEmpty else { return }
        let directory = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(atPath: directory.path)
        where [".frag", ".metal", ".problem", ".vert"].contains(where: file.hasSuffix) {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
        try ShaderTranslator.vertexShader.write(to: directory.appendingPathComponent("tango.vert"), atomically: true, encoding: .utf8)
        for entry in Self.corpus {
            try entry.source.write(to: directory.appendingPathComponent("\(entry.name).metal"), atomically: true, encoding: .utf8)
            switch ShaderTranslator.translate(entry.source) {
            case .success(let output):
                try output.fragment.write(to: directory.appendingPathComponent("\(entry.name).frag"), atomically: true, encoding: .utf8)
            case .failure(let problem):
                try "\(problem)\n".write(to: directory.appendingPathComponent("\(entry.name).problem"), atomically: true, encoding: .utf8)
            }
        }
    }

    // MARK: Rules

    func glsl(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) -> String {
        switch ShaderTranslator.translate(source) {
        case .success(let output): return output.fragment
        case .failure(let problem):
            Issue.record("\(problem)", sourceLocation: sourceLocation)
            return ""
        }
    }

    func problem(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) -> ShaderTranslator.Problem? {
        switch ShaderTranslator.translate(source) {
        case .success(let output):
            Issue.record("translated, but should not have:\n\(output.fragment)", sourceLocation: sourceLocation)
            return nil
        case .failure(let problem): return problem
        }
    }

    @Test func wordsGLSLKeepsAreRenamed() {
        let text = glsl("""
        struct Inputs { float sample = 1; float2 filter; };
        float common(float input) { float output = input * 2.0; return output; }
        float4 shader(Frame frame, Inputs in) {
            float texture = common(in.sample) + in.filter.x;
            return float4(texture);
        }
        """)
        #expect(text.contains("struct Inputs {\n    float tango_r_sample;\n    vec2 tango_r_filter;\n};"))
        #expect(text.contains("float tango_r_common(float tango_r_input)"))
        #expect(text.contains("float tango_r_output = (tango_r_input * 2.0);") || text.contains("float tango_r_output = tango_r_input * 2.0;"))
        #expect(text.contains("vec4 shader(Frame frame, Inputs tango_r_in)"))
        #expect(text.contains("tango_r_common(tango_r_in.tango_r_sample)"))
        #expect(text.contains("uniform float u_in_sample;"))
        #expect(text.contains("Inputs(u_in_sample, u_in_filter)"))
        // The uniform keeps the input's own name.
        if case .success(let output) = ShaderTranslator.translate("struct Inputs { float sample = 1; }; float4 shader(Frame frame, Inputs in) { return float4(in.sample); }") {
            #expect(output.uniforms.map(\.name) == ["u_in_sample"])
        }
    }

    @Test func typesAndTheirConstructors() {
        let text = glsl("""
        float4 shader(Frame frame, Inputs in) {
            half3 a = half3(1.0h, 0.5h, 0.25h);
            int2 b = int2(1, 2);
            uint c = 3u;
            bool3 d = bool3(true);
            float2x2 m = float2x2(1, 0, 0, 1);
            float3x2 n = float3x2(float2(1), float2(2), float2(3));
            return float4(a, float(b.x + int(c)) * m[0].x * n[2].y * float(d.x));
        }
        """)
        #expect(text.contains("vec3 a = vec3(1.0, 0.5, 0.25);"))
        #expect(text.contains("ivec2 b = ivec2(1, 2);"))
        #expect(text.contains("uint c = 3u;"))
        #expect(text.contains("bvec3 d = bvec3(true);"))
        #expect(text.contains("mat2 m = mat2(1, 0, 0, 1);"))
        #expect(text.contains("mat3x2 n = mat3x2(vec2(1), vec2(2), vec2(3));"))
    }

    @Test func wholeNumbersBecomeFloatsWhereMetalConverts() {
        let text = glsl("""
        float half_of(float x) { return x / 2; }
        float4 shader(Frame frame, Inputs in) {
            float a = 1;
            float b = a * 2 + 1 / 3.0;
            float2 f = frame.uv;
            f = f * f * (3 - 2 * f);
            int i = 4;
            float c = i * 0.5;
            float d = half_of(i);
            float e = a > 0 ? 1 : 0.5;
            a += 1;
            a = max(a, 0);
            float3 g = clamp(float3(a), 0, 1);
            float h = pow(a, 2);
            if (b >= 1) { return float4(0); }
            return float4(c + d + e + g.x + h);
        }
        """)
        #expect(text.contains("return (x / 2.0);") || text.contains("return x / 2.0;"))
        #expect(text.contains("float a = 1.0;"))
        #expect(text.contains("(a * 2.0) + (1.0 / 3.0)"))
        #expect(text.contains("(f * f) * (3.0 - (2.0 * f))"))
        #expect(text.contains("float c = float(i) * 0.5;"))
        #expect(text.contains("float d = half_of(float(i));"))
        #expect(text.contains("(a > 0.0) ? 1.0 : 0.5"))
        #expect(text.contains("a += 1.0;"))
        #expect(text.contains("max(a, 0.0)"))
        #expect(text.contains("clamp(vec3(a), 0.0, 1.0)"))
        #expect(text.contains("pow(a, 2.0)"))
        #expect(text.contains("if (b >= 1.0)"))
        #expect(text.contains("vec4(0)"))
        // A negative literal stays a literal.
        #expect(glsl("float4 shader(Frame frame, Inputs in) { float x = -1; return float4(x); }").contains("float x = -1.0;"))
        // An int that a float is added to is worked out in floats and truncated, as in Metal.
        #expect(glsl("float4 shader(Frame frame, Inputs in) { int n = 1; n += 0.5; return float4(n); }").contains("n = int(float(n) + 0.5);"))
    }

    @Test func metalFunctionsBecomeGLSLs() {
        let text = glsl("""
        float4 shader(Frame frame, Inputs in) {
            float a = atan2(frame.uv.y, frame.uv.x);
            float b = fmod(frame.position.x, 3.0);
            float2 c = fmod(frame.position, 3.0);
            float d = rsqrt(2.0) + saturate(a) + metal::max(a, b) + precise::sin(a);
            float3 e = saturate(float3(a, b, d));
            float f = select(1.0, 2.0, a > b);
            float g = length_squared(c) + fma(a, b, d) + M_PI_F;
            float2 h = round(c) + smoothstep(1.0, 0.0, c);
            if (g < 0) { discard_fragment(); }
            return float4(e, f + g + h.x);
        }
        """)
        #expect(text.contains("atan(frame.uv.y, frame.uv.x)"))
        #expect(text.contains("float tango_fmod(float x, float y) { return x - y * trunc(x / y); }"))
        #expect(text.contains("vec2 tango_fmod(vec2 x, vec2 y)"))
        #expect(text.contains("tango_fmod(frame.position.x, 3.0)"))
        #expect(text.contains("tango_fmod(frame.position, vec2(3.0))"))
        #expect(text.contains("inversesqrt(2.0)"))
        #expect(text.contains("clamp(a, 0.0, 1.0)"))
        #expect(text.contains("max(a, b)"))
        #expect(text.contains("sin(a)"))
        #expect(!text.contains("metal::") && !text.contains("precise::"))
        #expect(text.contains("clamp(vec3(a, b, d), 0.0, 1.0)"))
        #expect(text.contains("((a > b) ? 2.0 : 1.0)"))
        #expect(text.contains("dot(c, c)"))
        #expect(text.contains("((a * b) + d)"))
        #expect(text.contains("3.14159265358979"))
        #expect(text.contains("discard;"))
        // Metal's rounding and smoothstep, the same on every GPU.
        #expect(text.contains("vec2 tango_round(vec2 x) { return sign(x) * floor(abs(x) + 0.5); }"))
        #expect(text.contains("tango_smoothstep(vec2(1.0), vec2(0.0), c)"))
        #expect(text.contains("vec2 tango_smoothstep(vec2 a, vec2 b, vec2 x)"))
    }

    @Test func picturesAreReadThroughTheHelpers() throws {
        let output = try ShaderTranslator.translate("""
        float4 shader(Frame frame, Inputs in) {
            return content(frame, frame.position) + behind(frame, frame.position + float2(0, 4));
        }
        """).get()
        #expect(output.readsContent)
        #expect(output.readsBehind)
        #expect(!output.animates)
        #expect(output.fragment.contains("tango_content(frame, frame.position)"))
        #expect(output.fragment.contains("tango_behind(frame, frame.position + vec2(0, 4))"))
        let plain = try ShaderTranslator.translate("float4 shader(Frame frame, Inputs in) { return float4(frame.time); }").get()
        #expect(!plain.readsContent && !plain.readsBehind && plain.animates)
        #expect(plain.uniforms.isEmpty)
        // Without Inputs, the struct Metal gets is made here too.
        #expect(plain.fragment.contains("struct Inputs {\n    float tango_unused;\n};"))
        #expect(plain.fragment.contains("shader(tango_frame, Inputs(0.0))"))
    }

    @Test func structsAndBraces() {
        let text = glsl("""
        struct Light { float2 at; float3 color; float strength; };
        constant float weights[3] = { 0.25, 0.5, 0.25 };
        constexpr float scale = 2;
        static constant float2 offset = float2{1, 2};
        float3 shine(Light light, float2 p) { return light.color * light.strength / (1 + length(p - light.at)); }
        float4 shader(Frame frame, Inputs in) {
            Light light = { float2(10, 20), float3(1, 0.5, 0), 3 };
            Light other = Light{ offset, float3(1), 1 };
            float2 p = (float2){ 1, 2 } + (float2)(3);
            float total = 0;
            for (int i = 0; i < 3; i++) { total += weights[i]; }
            return float4(shine(light, frame.position) + shine(other, p) * scale * total, 1);
        }
        """)
        #expect(text.contains("struct Light {\n    vec2 at;\n    vec3 color;\n    float strength;\n};"))
        #expect(text.contains("const float weights[3] = float[3](0.25, 0.5, 0.25);"))
        #expect(text.contains("const float scale = 2.0;"))
        #expect(text.contains("const vec2 offset = vec2(1, 2);"))
        #expect(text.contains("Light light = Light(vec2(10, 20), vec3(1, 0.5, 0), 3.0);"))
        #expect(text.contains("Light other = Light(offset, vec3(1), 1.0);"))
        #expect(text.contains("vec2(1, 2) + vec2(3)"))
        #expect(text.contains("(1.0 + length(p - light.at))"))
    }

    @Test func everyFunctionIsDeclaredFirst() {
        let text = glsl("""
        float later(float x);
        float first(float x) { return later(x) * 2.0; }
        float later(float x) { return x + 1.0; }
        float4 shader(Frame frame, Inputs in) { return float4(first(frame.uv.x)); }
        """)
        let prototypes = text.range(of: "float first(float p0);")
        let definition = text.range(of: "float first(float x) {")
        #expect(prototypes != nil && definition != nil)
        if let prototypes, let definition { #expect(prototypes.lowerBound < definition.lowerBound) }
        #expect(text.contains("float later(float p0);"))
        #expect(text.contains("vec4 shader(Frame p0, Inputs p1);"))
    }

    @Test func comparingVectorsGivesVectors() {
        let text = glsl("""
        float4 shader(Frame frame, Inputs in) {
            bool2 inside = frame.uv < float2(0.5);
            float3 c = float3(1) == float3(1) ? float3(1) : float3(0);
            return all(inside) ? float4(c, 1) : float4(0);
        }
        """)
        #expect(text.contains("lessThan(frame.uv, vec2(0.5))"))
        #expect(text.contains("all(inside)"))
    }

    @Test func macrosAndCasts() {
        let text = glsl("""
        #include <metal_stdlib>
        using namespace metal;
        #define STEPS 4
        #define TAU 6.2831853
        float4 shader(Frame frame, Inputs in) {
            float sum = 0;
            for (int i = 0; i < STEPS; ++i) { sum += sin((float)i / STEPS * TAU); }
            int k = (int)(frame.uv.x * 10);
            return float4(sum + static_cast<float>(k % 3));
        }
        """)
        #expect(text.contains("i < 4"))
        #expect(text.contains("(float(i) / 4.0) * 6.2831853"))
        #expect(text.contains("int k = int(frame.uv.x * 10.0);"))
        #expect(text.contains("float(k % 3)"))
    }

    @Test func switchStatements() {
        let text = glsl("""
        float4 shader(Frame frame, Inputs in) {
            int band = int(frame.uv.x * 3);
            float3 c;
            switch (band) {
                case 0: c = float3(1, 0, 0); break;
                case 1: c = float3(0, 1, 0); break;
                default: c = float3(0, 0, 1);
            }
            return float4(c, 1);
        }
        """)
        #expect(text.contains("switch (band) {"))
        #expect(text.contains("case 0:"))
        #expect(text.contains("default:"))
    }

    // MARK: Refusals

    @Test func templatesAreRefused() {
        let found = problem("""
        struct Inputs { float a = 1; };

        template <typename T>
        T twice(T x) { return x * 2; }
        float4 shader(Frame frame, Inputs in) { return float4(twice(in.a)); }
        """)
        #expect(found?.line == 3)
        #expect(found?.message.contains("emplates") == true)
        #expect(found?.description.hasPrefix("Line 3: ") == true)
    }

    @Test func pointersAndReferencesAreRefused() {
        let reference = problem("""
        void grow(thread float &x) { x *= 2; }
        float4 shader(Frame frame, Inputs in) { float a = 1; grow(a); return float4(a); }
        """)
        #expect(reference?.line == 1)
        #expect(reference?.message.contains("References") == true)
        let pointer = problem("""
        float4 shader(Frame frame, Inputs in) {
            float a = 1;
            float *b = &a;
            return float4(*b);
        }
        """)
        #expect(pointer?.line == 3)
        #expect(pointer?.message.contains("Pointers") == true)
    }

    @Test func recursionIsRefused() {
        let direct = problem("""
        float fall(float x) {
            return x < 1 ? x : fall(x / 2);
        }
        float4 shader(Frame frame, Inputs in) { return float4(fall(frame.position.x)); }
        """)
        #expect(direct?.line == 1)
        #expect(direct?.message.contains("calls itself") == true)
        let mutual = problem("""
        float b(float x);
        float a(float x) { return x > 1 ? b(x - 1) : x; }

        float b(float x) { return a(x * 0.5); }
        float4 shader(Frame frame, Inputs in) { return float4(a(frame.uv.x)); }
        """)
        #expect(mutual?.message.contains("calls itself") == true)
    }

    @Test func texturesOfItsOwnAreRefused() {
        let found = problem("""
        struct Inputs { float a = 1; };
        float4 read(texture2d<float> t, float2 p) { return float4(p, 0, 1); }
        float4 shader(Frame frame, Inputs in) { return float4(in.a); }
        """)
        #expect(found?.line == 2)
        #expect(found?.message.contains("content(frame, point)") == true)
        let sampler = problem("""
        float4 shader(Frame frame, Inputs in) {
            constexpr sampler s(filter::linear);
            return float4(1);
        }
        """)
        #expect(sampler?.line == 2)
    }

    @Test func otherProblemsNameTheirLine() {
        #expect(problem("float4 shader(Frame frame, Inputs in) {\n    return float4(nowhere);\n}")?.line == 2)
        #expect(problem("float4 shader(Frame frame, Inputs in) {\n\n    float x = mystery(1.0);\n    return float4(x);\n}")?.message.contains("does not know the function mystery") == true)
        #expect(problem("float4 shade(Frame frame, Inputs in) { return float4(1); }")?.message.contains("float4 shader(Frame frame, Inputs in)") == true)
        #expect(problem("float4 shader(Frame frame, Inputs in) {\n    #if 1\n    return float4(1);\n    #endif\n}")?.line == 2)
        #expect(problem("float4 shader(Frame frame, Inputs in) {\n    float a = 5.0 % 2.0;\n    return float4(a);\n}")?.message.contains("fmod") == true)
        #expect(problem("struct Inputs { float3x3 m; };\nfloat4 shader(Frame frame, Inputs in) { return float4(1); }") != nil)
        // A comment does not move the line numbers.
        #expect(problem("/* one\n two */\n// three\nfloat4 shader(Frame frame, Inputs in) {\n    return nothing;\n}")?.line == 5)
    }

    @Test func theVertexShaderMatchesMetals() {
        #expect(ShaderTranslator.vertexShader.hasPrefix("#version 300 es"))
        #expect(ShaderTranslator.vertexShader.contains("out vec2 v_uv;"))
        #expect(ShaderTranslator.vertexShader.contains("1.0 - corner.y * 2.0"))
    }
}
