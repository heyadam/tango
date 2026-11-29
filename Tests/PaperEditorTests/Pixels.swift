import AppKit

extension NSBitmapImageRep {
    /// The color of a pixel, in sRGB, read in the picture's own color space.
    ///
    /// `colorAt(x:y:)` labels the values of any RGB picture that is not in the device's
    /// space as Generic RGB (`NSCalibratedRGBColorSpace`), whatever it really is. A picture
    /// of the prototype is sRGB (`ViewerSnapshot`, `PrototypeHost.picture`), so converting
    /// that color to sRGB would shift it: sRGB red would read as 255, 38, 0.
    func sRGBColorAt(x: Int, y: Int) -> NSColor? {
        guard let found = colorAt(x: x, y: y) else { return nil }
        guard found.type == .componentBased, found.colorSpace.colorSpaceModel == .rgb, colorSpace.colorSpaceModel == .rgb else {
            return found.usingColorSpace(.sRGB)
        }
        var components = [CGFloat](repeating: 0, count: found.numberOfComponents)
        found.getComponents(&components)
        return NSColor(colorSpace: colorSpace, components: components, count: components.count).usingColorSpace(.sRGB)
    }
}
