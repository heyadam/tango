import Metal
import QuartzCore

/// Composites the layers below a pane straight into the texture read by behind().
/// The visible layers belong to a window. A separate tree, cropped to the sample
/// area, lets CARenderer draw them without hiding or reparenting anything on screen.
final class GlassBackdrop {
    private let root = CALayer()
    private var renderer: CARenderer?
    private var texture: MTLTexture?
    private var copies: [ObjectIdentifier: CALayer] = [:]

    init() {
        root.isGeometryFlipped = ShaderSurface.flipsRoot
        root.anchorPoint = .zero
    }

    func draw(below pane: CALayer, in tree: CALayer, area: CGRect, scale: CGFloat,
              latest: [ObjectIdentifier: Any], compiler: ShaderCompiler) -> MTLTexture? {
        let width = ceil(area.width * scale), height = ceil(area.height * scale)
        guard area.origin.x.isFinite, area.origin.y.isFinite, width >= 1, height >= 1,
              width <= ShaderSurface.limit, height <= ShaderSurface.limit else { return nil }
        if texture?.width != Int(width) || texture?.height != Int(height) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: Int(width), height: Int(height), mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            guard let target = compiler.device.makeTexture(descriptor: descriptor) else { return nil }
            texture = target
            renderer = CARenderer(mtlTexture: target, options: [
                kCARendererColorSpace: ShaderSurface.colorSpace,
                kCARendererMetalCommandQueue: compiler.queue,
            ])
            renderer?.layer = root
        }
        guard let renderer, let texture else { return nil }

        // At every level on the path to the pane, stop at the child containing it.
        var path: [ObjectIdentifier: CALayer] = [:]
        var child = pane
        while child !== tree, let parent = child.superlayer {
            path[ObjectIdentifier(parent)] = child
            child = parent
        }
        guard child === tree else { return nil }
        var used: [ObjectIdentifier: CALayer] = [:]
        func copy(_ source: CALayer) -> CALayer {
            let key = ObjectIdentifier(source)
            let layer: CALayer
            if let cached = copies[key], type(of: cached) == type(of: source) {
                layer = cached
            } else if source is CATextLayer {
                layer = CATextLayer()
            } else {
                layer = source is CAShapeLayer ? CAShapeLayer() : CALayer()
            }
            used[key] = layer
            layer.bounds = source.bounds
            layer.anchorPoint = source.anchorPoint
            layer.position = source.position
            layer.transform = source.transform
            layer.opacity = source.opacity
            layer.masksToBounds = source.masksToBounds
            layer.cornerRadius = source.cornerRadius
            layer.cornerCurve = source.cornerCurve
            layer.borderWidth = source.borderWidth
            layer.borderColor = source.borderColor
            layer.backgroundColor = source.backgroundColor
            layer.shadowColor = source.shadowColor
            layer.shadowOpacity = source.shadowOpacity
            layer.shadowRadius = source.shadowRadius
            layer.shadowOffset = source.shadowOffset
            layer.shadowPath = source.shadowPath
            layer.contentsGravity = source.contentsGravity
            layer.contentsScale = source.contentsScale
            if let shape = source as? CAShapeLayer, let replica = layer as? CAShapeLayer {
                // A shape's path and stroke may extend outside its bounds.
                replica.path = shape.path
                replica.lineWidth = shape.lineWidth
                replica.strokeColor = shape.strokeColor
                replica.fillColor = shape.fillColor
            }
            if let text = source as? CATextLayer, let replica = layer as? CATextLayer {
                replica.string = text.string
                replica.font = text.font
                replica.fontSize = text.fontSize
                replica.foregroundColor = text.foregroundColor
                replica.alignmentMode = text.alignmentMode
                replica.truncationMode = text.truncationMode
                replica.isWrapped = text.isWrapped
            } else {
                layer.contents = latest[key] ?? source.contents
            }
            var children: [CALayer] = []
            for child in source.sublayers ?? [] {
                let last = path[key] === child
                if child !== pane, !child.isHidden, child.opacity > 0 {
                    if last || !LayerRenderer.outside(child, area: area, root: tree) {
                        children.append(copy(child))
                    }
                }
                if last { break }
            }
            if layer.sublayers ?? [] != children { layer.sublayers = children }
            return layer
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scene = copy(tree)
        scene.anchorPoint = .zero
        scene.position = CGPoint(x: -area.minX * scale, y: -area.minY * scale)
        scene.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        if root.sublayers?.first !== scene { root.sublayers = [scene] }
        copies = used
        CATransaction.commit()
        CATransaction.flush()

        compiler.clear(texture)
        renderer.bounds = root.bounds
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(root.bounds)
        renderer.render()
        renderer.endFrame()
        return texture
    }
}
