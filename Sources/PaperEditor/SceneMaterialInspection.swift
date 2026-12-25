import Foundation
import ImageIO
import PaperModel

/// Effective material values at the supplied pose, including inherited inputs.
/// Read dimensions from local asset headers without decompressing the image.
struct SceneMaterialInspection: Encodable {
    let name, id, shape: String
    let material: String?
    var inputs: [String: String] = [:]
    var textures: [String: String] = [:]
    var warnings: [String] = []

    init(scene: SceneUse, object: SceneObject, assets: [String: Data]) {
        name = object.name
        id = object.id
        shape = object.shape.rawValue
        material = object.materialID.flatMap { scene.object($0)?.name }
        let resolved = scene.applyingMaterials().object(id) ?? object
        let keys = SceneObject.materialKeys.union(["heightMap", "relief"])
        for input in SceneObject.inputs(for: resolved.shape) where keys.contains(input.id) {
            let value = resolved.value(input.id)
            if input.type == .text && value.textValue.isEmpty { continue }
            inputs[input.id] = String(describing: AssistantToolbox.plain(value))
        }
        for key in ["texture", "normalMap", "armMap", "emissionMap", "heightMap"] {
            guard let file = inputs[key] else { continue }
            if let data = assets[file], let src = CGImageSourceCreateWithData(data as CFData, nil),
               let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
               let w = info[kCGImagePropertyPixelWidth as String] as? Int,
               let h = info[kCGImagePropertyPixelHeight as String] as? Int {
                textures[key] = "\(file) · \(w)×\(h) px"
            } else if file.hasPrefix("polyhaven:") {
                textures[key] = "\(file) · external source"
            } else {
                textures[key] = "\(file) · size unavailable"
                warnings.append("\(key) has no readable image in this package.")
            }
        }
        for key in ["roughness", "metalness", "opacity", "transmission"] where inputs[key] != nil {
            if !(0...1).contains(resolved.number(key)) {
                warnings.append("\(key) is outside 0…1.")
            }
        }
    }
}
