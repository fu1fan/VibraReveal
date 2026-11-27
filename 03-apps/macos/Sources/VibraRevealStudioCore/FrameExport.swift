import AppKit
import ImageIO
import UniformTypeIdentifiers
import VibraRevealBackend

public enum FrameLayout: String, CaseIterable {
    case original = "原始", amplified = "放大", comparison = "对比"

    public var title: String { self == .comparison ? "并排（原始 / 放大）" : rawValue }
}

public struct FramePresentation {
    public let snapshot: DisplaySnapshot
    public let layout: FrameLayout
    public let originalSettings: AnalysisSettings
    public let resultSettings: AnalysisSettings
    public let annotated: Bool
    public init(_ snapshot: DisplaySnapshot, layout: FrameLayout, originalSettings: AnalysisSettings,
                resultSettings: AnalysisSettings, annotated: Bool) {
        self.snapshot = snapshot
        self.layout = layout
        self.originalSettings = originalSettings
        self.resultSettings = resultSettings
        self.annotated = annotated
    }

    func render() throws -> CGImage {
        let width = snapshot.width, height = snapshot.height
        let both = layout == .comparison
        let outputWidth = both ? 2 * width : width
        guard let context = CGContext(data: nil, width: outputWidth, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw BackendError.resource("无法分配画面导出缓冲区")
        }
        let layers: [([Float], AnalysisSettings)] = {
            switch layout {
            case .original: return [(snapshot.original, originalSettings)]
            case .amplified: return [(snapshot.amplified, resultSettings)]
            case .comparison: return [(snapshot.original, originalSettings), (snapshot.amplified, resultSettings)]
            }
        }()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for (column, layer) in layers.enumerated() {
            guard layer.0.count == width * height, layer.0.allSatisfy(\.isFinite) else {
                throw BackendError.invalid("导出画面包含无效像素")
            }
            let bytes = Data(layer.0.map { UInt8((max(0, min(1, $0)) * 255).rounded()) })
            guard let provider = CGDataProvider(data: bytes as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                      decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw BackendError.resource("无法生成导出画面")
            }
            context.saveGState()
            context.translateBy(x: CGFloat(column * width), y: 0)
            context.clip(to: bounds)
            context.interpolationQuality = .none
            context.draw(image, in: bounds)
            if annotated { drawAnnotations(layer.1, in: context, height: height) }
            context.restoreGState()
        }
        guard let image = context.makeImage() else { throw BackendError.resource("无法完成导出图像") }
        return image
    }

    private func drawAnnotations(_ settings: AnalysisSettings, in context: CGContext, height: Int) {
        let size = CGFloat(max(9, min(24, height / 36)))
        let lineWidth = max(1, size / 9)
        context.setStrokeColor(CGColor(red: 0.12, green: 0.87, blue: 0.99, alpha: 1))
        context.setLineWidth(lineWidth)
        if let roi = settings.roi {
            let rect = CGRect(x: CGFloat(roi.x), y: CGFloat(height) - CGFloat(roi.y) - CGFloat(roi.height),
                              width: CGFloat(roi.width), height: CGFloat(roi.height))
            context.stroke(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for point in settings.points {
            let center = CGPoint(x: CGFloat(point.x) + 0.5, y: CGFloat(height) - CGFloat(point.y) - 0.5)
            let radius = size * 0.3
            context.move(to: CGPoint(x: center.x - radius, y: center.y))
            context.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            context.move(to: CGPoint(x: center.x, y: center.y - radius))
            context.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.strokePath()
            (point.name as NSString).draw(at: CGPoint(x: center.x + radius + 1, y: center.y), withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.72)
            ])
        }
    }
}

extension StudioExporter {
    public static func png(frame: FramePresentation, to url: URL, protection: ExportProtection = ExportProtection(),
                           cancelled: () -> Bool = { false }) throws {
        try AtomicExport.write(to: url, protection: protection, cancelled: cancelled) { temporary in
            let image = try frame.render()
            guard let sink = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw BackendError.resource("无法创建 PNG")
            }
            CGImageDestinationAddImage(sink, image, nil)
            guard CGImageDestinationFinalize(sink) else { throw BackendError.resource("PNG 编码失败") }
        }
    }
}
