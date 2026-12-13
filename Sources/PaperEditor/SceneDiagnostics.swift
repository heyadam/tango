import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperModel
import simd

enum SceneDiagnostics {
    /// Bounded image analysis of the actual preview (including effects and
    /// overlays). A flat corner background is necessary for a margin estimate.
    static func picture(_ jpeg: Data) -> String? {
        let n = 96
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
              ] as CFDictionary),
              let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        let bg = Int(data[0])
        let flat = [n-1,n*n-n,n*n-1].allSatisfy { abs(Int(data[$0])-bg) <= 10 }
        var dark = 0, white = 0, isolated = 0
        var x0 = n, y0 = n, x1 = -1, y1 = -1
        for i in 0..<n*n {
            let l = Int(data[i]), x = i%n, y = i/n
            if l < 6 { dark += 1 }
            if l > 249 { white += 1 }
            if flat && abs(l-bg) > 26 {
                x0 = min(x0,x); x1 = max(x1,x)
                y0 = min(y0,y); y1 = max(y1,y)
            }
            if x>0 && x<n-1 && y>0 && y<n-1 {
                let a = Int(data[i-1]), b = Int(data[i+1]), c = Int(data[i-n]), d = Int(data[i+n])
                if abs(4*l-a-b-c-d)>144 && max(a,b,c,d)-min(a,b,c,d)<24 { isolated += 1 }
            }
        }
        var result = "near black \(dark*100/(n*n))%, near white \(white*100/(n*n))%, isolated contrast peaks \(isolated) (noise or fine detail)"
        if x1>=x0 {
            let margin = min(x0,y0,n-1-x1,n-1-y1)
            result += ", estimated minimum margin \(margin*100/n)%"
            if margin == 0 { result += " (check cropping)" }
        }
        return result
    }

    static func geometry(_ scene: SceneUse, space: SceneSpace) -> [String] {
        var floor: Float?, bottom: Float?
        var materials = [String:Int]()
        for item in scene.objects {
            guard let pose = space[item.id], pose.visible else { continue }
            let t = pose.world
            if item.shape == .plane {
                if abs(t.columns.0.y)+abs(t.columns.2.y)<0.0001 && item.values["heightMap"] == nil {
                    floor = min(floor ?? .infinity, t.columns.3.y)
                }
                continue
            }
            guard item.takesMaterial, item.shape != .particles else { continue }
            let low = t.columns.3.y - (abs(t.columns.0.y)+abs(t.columns.1.y)+abs(t.columns.2.y))*0.5
            bottom = min(bottom ?? .infinity, low)
            if item.materialID == nil {
                let key = ["color","roughness","metalness","texture","surfaceFinish"].map { item.value($0).summary }.joined(separator:"|")
                materials[key, default: 0] += 1
            }
        }
        var notes = [String]()
        if let floor, let bottom, bottom.isFinite, floor.isFinite, bottom-floor > 0.02 {
            notes.append(String(format:"Check floating geometry. Estimated gap above lowest horizontal plane %.3g.", bottom-floor))
        }
        if let copies = materials.values.max(), copies >= 6 {
            notes.append("\(copies) surfaces repeat the same base finish. Consider a shared material or variation.")
        }
        return notes
    }
}
