import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit

/// Applies crop, rotate/flip, deinterlace, colour effects, scaling (zoom mode) and watermark to one frame.
/// Used for both conversion and the editor's live preview, so what you see is what you get.
public struct FrameProcessor: @unchecked Sendable {
    public let edits: EditOptions
    public let renderSize: CGSize
    public let zoomMode: ZoomMode
    private let watermarkImage: CIImage?

    public init(edits: EditOptions, renderSize: CGSize, zoomMode: ZoomMode) {
        self.edits = edits
        self.renderSize = renderSize
        self.zoomMode = zoomMode
        self.watermarkImage = FrameProcessor.makeWatermark(edits.watermark, renderSize: renderSize)
    }

    /// Size of the picture after crop and rotation, before scaling.
    public static func editedSize(source: CGSize, edits: EditOptions) -> CGSize {
        var s = source
        if let c = edits.crop {
            s = CGSize(width: min(c.width, source.width), height: min(c.height, source.height))
        }
        if edits.rotation % 180 != 0 { s = CGSize(width: s.height, height: s.width) }
        return s
    }

    /// Output frame size from the profile, keeping aspect when only one side is given; always even.
    public static func outputSize(source: CGSize, edits: EditOptions, video: VideoSettings) -> CGSize {
        let edited = editedSize(source: source, edits: edits)
        var w = Double(video.width ?? 0), h = Double(video.height ?? 0)
        let aspect = video.aspectRatio ?? Double(edited.width / max(edited.height, 1))
        if w == 0 && h == 0 { h = Double(edited.height); w = h * aspect }
        else if w == 0 { w = h * aspect }
        else if h == 0 { h = w / aspect }
        else if video.aspectRatio != nil { w = h * aspect }
        func even(_ v: Double) -> CGFloat { CGFloat(max(2, Int(v.rounded()) & ~1)) }
        return CGSize(width: even(w), height: even(h))
    }

    public func process(_ input: CIImage) -> CIImage {
        var img = input.transformed(by: CGAffineTransform(translationX: -input.extent.minX, y: -input.extent.minY))
        let src = img.extent.size

        if edits.deinterlace {
            // Blend deinterlace: halve vertical resolution, then scale back up.
            let half = img.transformed(by: CGAffineTransform(scaleX: 1, y: 0.5))
            img = half.samplingLinear().transformed(by: CGAffineTransform(scaleX: 1, y: 2)).cropped(to: CGRect(origin: .zero, size: src))
        }
        if let c = edits.crop {
            let rect = CGRect(x: c.left, y: Double(src.height) - c.top - c.height, width: c.width, height: c.height)
                .intersection(CGRect(origin: .zero, size: src))
            if !rect.isEmpty {
                img = img.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            }
        }
        if edits.flipHorizontal || edits.flipVertical {
            let e = img.extent
            img = img.transformed(by: CGAffineTransform(translationX: edits.flipHorizontal ? e.width : 0, y: edits.flipVertical ? e.height : 0)
                .scaledBy(x: edits.flipHorizontal ? -1 : 1, y: edits.flipVertical ? -1 : 1))
        }
        let rot = ((edits.rotation % 360) + 360) % 360
        if rot != 0 {
            // Clockwise rotation in a y-up coordinate system is a negative angle.
            img = img.transformed(by: CGAffineTransform(rotationAngle: -CGFloat(rot) * .pi / 180))
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        if edits.brightness != 0 || edits.contrast != 1 || edits.saturation != 1 {
            let f = CIFilter.colorControls()
            f.inputImage = img
            f.brightness = Float(edits.brightness)
            f.contrast = Float(edits.contrast)
            f.saturation = Float(edits.saturation)
            img = f.outputImage ?? img
        }
        if edits.hue != 0 {
            let f = CIFilter.hueAdjust()
            f.inputImage = img
            f.angle = Float(edits.hue * .pi / 180)
            img = f.outputImage ?? img
        }
        img = fit(img)
        if let wm = watermarkImage { img = wm.composited(over: img) }
        return img.cropped(to: CGRect(origin: .zero, size: renderSize))
    }

    private func fit(_ img: CIImage) -> CIImage {
        let e = img.extent.size
        let canvas = CGRect(origin: .zero, size: renderSize)
        guard e.width > 0, e.height > 0 else { return img }
        let sx = renderSize.width / e.width, sy = renderSize.height / e.height
        let t: CGAffineTransform
        switch zoomMode {
        case .full:
            t = CGAffineTransform(scaleX: sx, y: sy)
        case .letterbox, .panScan, .medium:
            let fitS = min(sx, sy), fillS = max(sx, sy)
            let s = zoomMode == .letterbox ? fitS : zoomMode == .panScan ? fillS : (fitS + fillS) / 2
            let w = e.width * s, h = e.height * s
            t = CGAffineTransform(translationX: (renderSize.width - w) / 2, y: (renderSize.height - h) / 2).scaledBy(x: s, y: s)
        }
        let scaled = img.samplingLinear().transformed(by: t)
        return scaled.composited(over: CIImage(color: .black).cropped(to: canvas)).cropped(to: canvas)
    }

    private static func makeWatermark(_ w: Watermark?, renderSize: CGSize) -> CIImage? {
        guard let w, !w.isEmpty, renderSize.width > 0 else { return nil }
        var mark: CIImage?
        switch w.kind {
        case .text:
            let size = max(8, renderSize.height * w.relativeSize)
            let font = NSFont(name: w.fontName, size: size) ?? NSFont.boldSystemFont(ofSize: size)
            let c = w.color + [1, 1, 1, 1]
            let color = NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3])
            let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = size * 0.08; shadow.shadowOffset = NSSize(width: 0, height: -size * 0.04)
            let text = NSAttributedString(string: w.text, attributes: [.font: font, .foregroundColor: color, .shadow: shadow])
            let f = CIFilter.attributedTextImageGenerator()
            f.text = text; f.scaleFactor = 1
            mark = f.outputImage
        case .image:
            guard let path = w.imagePath, let img = CIImage(contentsOf: URL(fileURLWithPath: path)) else { return nil }
            let target = renderSize.width * w.imageScale
            let s = target / max(img.extent.width, 1)
            mark = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        guard var m = mark else { return nil }
        m = m.transformed(by: CGAffineTransform(translationX: -m.extent.minX, y: -m.extent.minY))
        if w.opacity < 1 {
            let f = CIFilter.colorMatrix()
            f.inputImage = m
            f.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, w.opacity)))
            m = f.outputImage ?? m
        }
        let margin = renderSize.height * 0.03
        let mw = m.extent.width, mh = m.extent.height
        let x: CGFloat, y: CGFloat
        switch w.position {
        case .topLeft: x = margin; y = renderSize.height - mh - margin
        case .topRight: x = renderSize.width - mw - margin; y = renderSize.height - mh - margin
        case .bottomLeft: x = margin; y = margin
        case .bottomRight: x = renderSize.width - mw - margin; y = margin
        case .center: x = (renderSize.width - mw) / 2; y = (renderSize.height - mh) / 2
        }
        return m.transformed(by: CGAffineTransform(translationX: x, y: y))
    }
}
