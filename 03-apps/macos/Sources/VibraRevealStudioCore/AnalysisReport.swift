import AppKit
import VibraRevealBackend
import VibraRevealTransport

/// Optional context for a report prepared from the Studio workspace.
public struct ReportEvidence {
    public var provenance: AssetProvenance
    public var sourceSHA256: String
    public var bitDepth: Int
    public var quality: SamplingQuality
    public var selectedQuality: SamplingQuality?
    public var frame: FramePresentation
    public init(provenance: AssetProvenance, sourceSHA256: String, bitDepth: Int,
                quality: SamplingQuality, selectedQuality: SamplingQuality? = nil, frame: FramePresentation) {
        self.provenance = provenance
        self.sourceSHA256 = sourceSHA256
        self.bitDepth = bitDepth
        self.quality = quality
        self.selectedQuality = selectedQuality
        self.frame = frame
    }
}

extension StudioExporter {
    public static func report(result: ResultStore, sourceName: String, to url: URL,
                              evidence: ReportEvidence? = nil, protection: ExportProtection = ExportProtection(),
                              cancelled: () -> Bool = { false }) throws {
        try AtomicExport.write(to: url, protection: protection.adding([result.directory]), cancelled: cancelled) { temporary in
            var page = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let sink = CGDataConsumer(url: temporary as CFURL),
                  let context = CGContext(consumer: sink, mediaBox: &page, nil) else {
                throw BackendError.resource("无法创建 PDF 报告")
            }
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = graphics
            context.beginPDFPage(nil)
            let report = result.result.report, settings = result.result.settings
            var cursor: CGFloat = 795
            var pageNumber = 1
            func finishPage() {
                let footer = "VibraReveal Studio  ·  \(pageNumber)" as NSString
                footer.draw(at: CGPoint(x: 42, y: 22), withAttributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.darkGray])
                context.endPDFPage()
            }
            func nextPage() {
                finishPage()
                pageNumber += 1
                context.beginPDFPage(nil)
                cursor = 795
            }
            func line(_ value: String, title: Bool = false) {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: title ? 19 : 11, weight: title ? .semibold : .regular), .foregroundColor: NSColor.black]
                let paragraph = NSAttributedString(string: value, attributes: attrs)
                let layout = NSLayoutManager()
                let storage = NSTextStorage(attributedString: paragraph)
                storage.addLayoutManager(layout)
                // TextKit splits long notes and file names across report pages.
                var glyph = 0
                while glyph < layout.numberOfGlyphs {
                    if cursor < 65 { nextPage() }
                    let container = NSTextContainer(size: NSSize(width: 511, height: cursor - 42))
                    container.lineFragmentPadding = 0
                    layout.addTextContainer(container)
                    let range = layout.glyphRange(for: container)
                    guard range.length > 0 else { nextPage(); continue }
                    let used = ceil(layout.usedRect(for: container).height)
                    let part = storage.attributedSubstring(from: layout.characterRange(forGlyphRange: range, actualGlyphRange: nil))
                    part.draw(with: CGRect(x: 42, y: cursor - used - 2, width: 511, height: used + 2), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    cursor -= used + (title ? 12 : 7)
                    glyph = NSMaxRange(range)
                }
            }
            line("VibraReveal 分析报告", title: true)
            line("素材：\(sourceName)")
            line("生成时间：\(result.result.created)")
            if let evidence {
                let origin = evidence.provenance
                line("来源：\(origin.formatLabel(bits: evidence.bitDepth))")
                if let name = origin.source { line("导入视频：\(URL(fileURLWithPath: name).lastPathComponent)") }
                if let digest = origin.sourceSHA256 { line("原视频 SHA-256：\(digest)") }
                line("归档 SHA-256：\(evidence.sourceSHA256)")
                if let experiment = origin.experimentName, !experiment.isEmpty { line("实验：\(experiment)") }
                if let note = origin.conditionNote, !note.isEmpty { line("工况：\(note)") }
                if let time = origin.recordRequestedAt { line("主机请求开始录像：\(time.ISO8601Format())") }
                if let exposure = origin.exposureLines { line("录制起始曝光：\(exposure) 行") }
                if let timing = origin.timing { line("时间戳来源：\(timing)") }
                line("全片采样质量：\(evidence.quality.summary)")
                line("全片容差外间隔：\(evidence.quality.nominalOutliers) · 序号缺失：\(evidence.quality.sequenceGaps)")
                if let selected = evidence.selectedQuality {
                    line("处理区间采样质量：\(selected.summary)")
                    line("区间容差外间隔：\(selected.nominalOutliers) · 序号缺失：\(selected.sequenceGaps)")
                }
            }
            line("完整片段零相位 / 多尺度局部相位 · 结果 \(result.result.id.uuidString)")
            line("处理区间：\(settings.startFrame) – \(settings.endFrame ?? (settings.startFrame + report.frameCount - 1)) 帧 · \(report.frameCount) 个输出样本")
            line("采样率：\(report.sampleRate) Hz · 频带：\(report.lowHz) – \(report.highHz) Hz · 增益：×\(report.amplification)")
            line("ROI：x=\(report.roi.x), y=\(report.roi.y), \(report.roi.width) × \(report.roi.height)")
            line("测量单位为 rad（局部相位）；显示增益仅应用于画面。")
            if let timebase = result.result.timebase {
                line("派生时基：线性插值到均匀时间网格。源标称 \(timebase.nominalFPS) fps。")
                line("插值样本没有唯一原始帧。原始 RAW 或导入归档保留采集时间戳。")
            } else {
                line("分析时基：原始采样网格")
            }
            for measurement in report.measurements {
                if cancelled() { throw CancellationError() }
                let full = measurement.spectrum.peakFrequencyHz.map { String(format: "%.3f Hz", $0) } ?? "无可靠主峰"
                let band = measurement.spectrum.peakFrequency(in: report.lowHz...report.highHz).map { String(format: "%.3f Hz", $0) } ?? "无有效频点"
                line("\(measurement.point.name) [\(measurement.point.x), \(measurement.point.y)]  全谱主峰 \(full) · 带内主峰 \(band)")
            }
            if let evidence {
                if cancelled() { throw CancellationError() }
                let image = try evidence.frame.render()
                let imageHeight = min(550, 511 * CGFloat(image.height) / CGFloat(image.width))
                if cursor < imageHeight + 142 { nextPage() }
                else { cursor -= 12 }
                line("原始与放大画面", title: true)
                line("源帧 \(evidence.frame.snapshot.frameIndex) · 左侧原始 / 右侧放大 · \(evidence.frame.annotated ? "含 ROI 和测点标注" : "未叠加标注")")
                if result.result.timebase != nil { line("放大画面来自派生时间网格，按序号对照；插值时刻与源帧时刻可能不同。") }
                let scale = min(511 / CGFloat(image.width), imageHeight / CGFloat(image.height))
                context.draw(image, in: CGRect(x: 42, y: cursor - CGFloat(image.height) * scale, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale))
                for measurement in report.measurements {
                    if cancelled() { throw CancellationError() }
                    nextPage()
                    line(measurement.point.name, title: true)
                    line("源坐标 (\(measurement.point.x), \(measurement.point.y)) · 观测分辨率 \(String(format: "%.3g", measurement.spectrum.observationResolutionHz)) Hz")
                    let duration = Double(max(0, measurement.input.count - 1)) / measurement.sampleRate
                    plot(measurement.input, "输入相位 · rad", extent: duration, xUnit: "s", context: context, top: 695)
                    plot(measurement.filtered, "带通相位 · rad", extent: duration, xUnit: "s", context: context, top: 477)
                    plot(measurement.spectrum.amplitude, "输入幅值谱 · rad", extent: measurement.spectrum.frequencyHz.last ?? 0, xUnit: "Hz", zeroBaseline: true, context: context, top: 259)
                }
            }
            finishPage()
            context.closePDF()
            guard let pdf = CGPDFDocument(temporary as CFURL), pdf.numberOfPages > 0 else { throw TransportError.io("PDF 导出校验失败") }
        }
    }

    private static func plot(_ values: [Double], _ title: String, extent: Double, xUnit: String, zeroBaseline: Bool = false, context: CGContext, top: CGFloat) {
        let rect = CGRect(x: 86, y: top - 135, width: 451, height: 122)
        let font = NSFont.systemFont(ofSize: 10)
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        label(title, rect.minX, top)
        guard !values.isEmpty, let minValue = values.min(), let maxValue = values.max() else { return }
        let hi = maxValue == minValue ? maxValue + 0.5 : maxValue
        let lo = zeroBaseline ? 0 : (maxValue == minValue ? minValue - 0.5 : minValue)
        context.setLineWidth(0.7)
        context.setStrokeColor(CGColor(gray: 0.72, alpha: 1))
        context.stroke(rect)
        label(String(format: "%.3g", hi), 42, rect.maxY - 7)
        label(String(format: "%.3g", lo), 42, rect.minY - 4)
        for step in 0...4 {
            let fraction = CGFloat(step) / 4
            let x = rect.minX + fraction * rect.width
            if step > 0 && step < 4 {
                context.setStrokeColor(CGColor(gray: 0.9, alpha: 1))
                context.move(to: CGPoint(x: x, y: rect.minY))
                context.addLine(to: CGPoint(x: x, y: rect.maxY))
                context.strokePath()
            }
            let tick = String(format: "%.3g", Double(fraction) * extent)
            label(step == 4 ? tick + " " + xUnit : tick, step == 4 ? x - 31 : x, rect.minY - 18)
        }
        context.setStrokeColor(CGColor(red: 0.06, green: 0.37, blue: 0.56, alpha: 1))
        context.setLineWidth(1.2)
        let indices = PlotEnvelope.indices(values: values, pixelColumns: Int(rect.width * 2))
        for (position, index) in indices.enumerated() {
            let x = rect.minX + CGFloat(index) / CGFloat(max(1, values.count - 1)) * rect.width
            let y = rect.minY + CGFloat((values[index] - lo) / (hi - lo)) * rect.height
            if position == 0 { context.move(to: CGPoint(x: x, y: y)) }
            else { context.addLine(to: CGPoint(x: x, y: y)) }
        }
        context.strokePath()
    }
}
