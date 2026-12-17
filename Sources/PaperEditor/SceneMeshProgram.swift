import CryptoKit
import Foundation
import JavaScriptCore
import PaperEngine
import PaperModel
import simd

/// Run an authoring recipe once. Its only output is validated numbers and
/// ordinary scene fields. Opening or playing the document never executes it.
nonisolated enum SceneMeshProgram {
    typealias Problem = AssistantToolbox.Problem
    struct Part: Sendable {
        let name: String
        let fields: String
        let center: SIMD3<Float>
        let span: Float
        let asset: String
        let data: Data
    }
    private struct Geometry: Decodable {
        let name: String
        let fields: String
        let v: [Float]
        let f: [Int]
    }

    static func build(_ source: String) throws -> [Part] {
        guard (1...65536).contains(source.utf8.count),
              let url = Bundle.module.url(forResource: "mesh", withExtension: "js", subdirectory: "Assistant"),
              let context = JSContext() else { throw Problem("mesh must be JavaScript up to 64 KiB.") }
        let library = try String(contentsOf: url, encoding: .utf8)
        let watchdog = Script.Watchdog(context, seconds: 2)
        context.setObject(source, forKeyedSubscript: "source" as NSString)
        var text: String?
        var failure: String?
        let stopped = watchdog.run {
            let result = context.evaluateScript(library)
            if let exception = context.exception {
                failure = String((exception.toString() ?? "invalid script").prefix(320))
            } else if let result, result.isString {
                text = result.toString()
            }
        }
        if stopped { throw Problem("Mesh exceeded two seconds. Reduce subdivisions or copies.") }
        if let failure { throw Problem("Mesh: " + failure) }
        guard let text, text.utf8.count <= 24 * 1024 * 1024,
              let geometry = try? JSONDecoder().decode([Geometry].self, from: Data(text.utf8)),
              (1...32).contains(geometry.count),
              geometry.reduce(0, { $0 + $1.v.count }) <= 750000,
              geometry.reduce(0, { $0 + $1.f.count }) <= 720000 else {
            throw Problem("Use part(name, fields) and finite coordinates. Limit 32 parts, 150k vertices, 240k triangles.")
        }
        return try geometry.map(encode)
    }

    private static func encode(_ item: Geometry) throws -> Part {
        let count = item.v.count / 5
        guard item.fields.utf8.count <= 4096, (1...128).contains(item.name.count),
              count >= 3, item.v.count.isMultiple(of: 5), item.v.allSatisfy({ abs($0) <= 1e5 }),
              !item.f.isEmpty, item.f.count.isMultiple(of: 3),
              item.f.allSatisfy({ (0..<count).contains($0) }) else {
            throw Problem("Invalid mesh coordinates or triangle indices in \(item.name.prefix(96)).")
        }
        func point(_ i: Int) -> SIMD3<Float> {
            SIMD3(item.v[5*i], item.v[5*i+1], item.v[5*i+2])
        }
        var normals = [SIMD3<Float>](repeating: .zero, count: count)
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var faces = ""
        for i in stride(from: 0, to: item.f.count, by: 3) {
            let a = item.f[i], b = item.f[i+1], c = item.f[i+2]
            let n = simd_cross(point(b)-point(a), point(c)-point(a))
            guard simd_length_squared(n) > 1e-24 else { continue }
            normals[a] += n
            normals[b] += n
            normals[c] += n
            faces += "f"
            for j in [a,b,c] {
                low = simd_min(low, point(j))
                high = simd_max(high, point(j))
                let k = String(j+1)
                faces += " \(k)/\(k)/\(k)"
            }
            faces += "\n"
        }
        guard !faces.isEmpty else { throw Problem("No nondegenerate triangles in \(item.name).") }
        var obj = ""
        for i in normals.indices {
            let p = point(i)
            let n = simd_length_squared(normals[i]) > 1e-24 ? simd_normalize(normals[i]) : SIMD3<Float>(0,1,0)
            obj += "v \(p.x) \(p.y) \(p.z)\nvt \(item.v[5*i+3]) \(item.v[5*i+4])\nvn \(n.x) \(n.y) \(n.z)\n"
        }
        let data = Data((obj+faces).utf8)
        let hash = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        // Undo the renderer's centered unit fit to preserve the shared coordinate system.
        return Part(name: item.name, fields: item.fields, center: (low+high)/2,
                    span: (high-low).max(), asset: "Mesh-\(hash).obj", data: data)
    }
}

extension AssistantToolbox {
    func meshObjects(_ raw: Any, scene: SceneUse) throws -> [[String: Any]] {
        guard let source = raw as? String else { throw Problem("mesh takes a JavaScript string.") }
        let parts = try preparation?.meshes[source]?.get() ?? SceneMeshProgram.build(source)
        var assets = store.assets
        var objects = [[String: Any]]()
        var names = Set<String>()
        for part in parts {
            let name = part.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, names.insert(name.lowercased()).inserted,
                  var fields = try JSONSerialization.jsonObject(with: Data(part.fields.utf8)) as? [String: Any],
                  fields.keys.allSatisfy({ SceneObject.input($0) != nil || $0 == "parent" || $0 == "material" }) else {
                throw Problem("Use distinct part names and ordinary object inputs for \(name).")
            }
            if let old = scene.object(named: name), old.modelName?.hasPrefix("Mesh-") != true {
                throw Problem("Name \(name) already in use. Choose a fresh part name.")
            }
            if let old = assets[part.asset], old != part.data { throw Problem("Mesh asset conflict.") }
            assets[part.asset] = part.data
            fields["name"] = name
            fields["model"] = part.asset
            fields["shape"] = "model"
            fields["x"] = Double(part.center.x)
            fields["y"] = Double(part.center.y)
            fields["z"] = Double(part.center.z)
            fields["scale"] = Double(part.span)
            objects.append(fields)
        }
        store.assets = assets
        return objects
    }
}
