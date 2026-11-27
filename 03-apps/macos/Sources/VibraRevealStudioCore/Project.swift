import Foundation
import VibraRevealBackend
import VibraRevealTransport

public struct AnalysisSettings: Codable, Equatable {
    public var lowHz = 6.0
    public var highHz = 10.0
    public var gain: Float = 20
    public var levels = 3
    public var roi: Region?
    public var points: [MeasurementPoint] = []
    public var startFrame = 0
    public var endFrame: Int?
    public var referencePoint: UUID?
    public var resampleTimebase:Bool?
    public init() {}
    /// Reference selection only changes a comparison, not generated pixels or signals.
    public func matchesGeneratedResult(_ result: AnalysisSettings) -> Bool {
        var lhs=self, rhs=result
        lhs.referencePoint=nil; rhs.referencePoint=nil
        return lhs == rhs
    }
    /// Inclusive, zero-based frame interval, shared by numeric and drag editing.
    public mutating func setInterval(frameCount: Int, start: Int? = nil, end: Int? = nil) {
        guard frameCount > 0 else { startFrame=0; endFrame=nil; return }
        let last=frameCount-1
        startFrame=max(0,min(last,startFrame))
        endFrame=max(startFrame,min(last,endFrame ?? last))
        if let start { startFrame=max(0,min(endFrame!,start)) }
        if let end { endFrame=max(startFrame,min(last,end)) }
    }
    public func selectedQuality(in archive: IndexedArchive) -> SamplingQuality {
        let first = max(0,min(archive.count-1,startFrame))
        let last = max(first,min(archive.count-1,endFrame ?? archive.count-1))
        return archive.timing.quality(in:first...last)
    }

    public func analysisFPS(in archive: IndexedArchive) -> Double {
        resampleTimebase == true ? selectedQuality(in:archive).effectiveFPS : archive.info.fps
    }

    public func configuration(fps: Double) -> Configuration {
        Configuration(fps:fps, lowHz:lowHz, highHz:highHz, amplification:gain, levels:levels, roi:roi,
                      maxWorkingPixels:16_777_216, maxWorkingBytes:1_073_741_824, adaptive:false,
                      mode:.offline,temporalFilter:.zeroPhase)
    }
}
public struct ProjectDocument: Codable {
    public var version = 1
    public var title: String
    public var provenance: AssetProvenance?
    public var sourcePath: String
    public var relativeSourcePath: String?
    public var sourceFileBytes: UInt64
    public var sourceSHA256: String
    public var sourceModified: Date?
    public var settings: AnalysisSettings
    public var results: [SavedResult]
    public var playhead: Int
    public init(title: String, source: IndexedArchive, settings: AnalysisSettings, results: [SavedResult] = [], playhead: Int = 0) throws {
        self.title = title; sourcePath = source.url.path; sourceFileBytes = source.statistics.fileBytes;sourceSHA256=source.sha256
        sourceModified = try FileManager.default.attributesOfItem(atPath:source.url.path)[.modificationDate] as? Date
        self.settings = settings; self.results = results; self.playhead = playhead
    }
    public func sourceCandidates(for package: URL) -> [URL] {
        let parent = package.deletingLastPathComponent()
        let original = URL(fileURLWithPath: sourcePath)
        var candidates: [URL] = []
        if let relativeSourcePath, !relativeSourcePath.hasPrefix("/") {
            candidates.append(parent.appendingPathComponent(relativeSourcePath).standardizedFileURL)
        }
        candidates.append(original)
        candidates.append(parent.appendingPathComponent(original.lastPathComponent))
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
    private func relativePath(for package: URL) -> String {
        let base = package.deletingLastPathComponent().standardizedFileURL.pathComponents
        let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.pathComponents
        let common = zip(base, source).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: base.count-common) + source.dropFirst(common)).joined(separator: "/")
    }
    public func matches(_ archive: IndexedArchive) -> Bool {
        sourceFileBytes == archive.statistics.fileBytes && sourceSHA256 == archive.sha256
    }
    public static func read(from url: URL) throws -> ProjectDocument {
        let value = try JSONDecoder().decode(Self.self,from:Data(contentsOf:url.appendingPathComponent("project.json")))
        guard value.version == 1 else { throw TransportError.invalid("不支持的工程版本") }
        guard Set(value.results.map(\.id)).count == value.results.count,
              value.results.allSatisfy({ $0.sourceSHA256 == nil || $0.sourceSHA256 == value.sourceSHA256 }) else {
            throw TransportError.invalid("工程结果与源录像标识不一致")
        }
        return value
    }
    public func write(to url: URL, resultSources: [UUID: URL], cancelled: () -> Bool = { false }) throws {
        if cancelled() { throw CancellationError() }
        let fm = FileManager.default
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID()).partial")
        try fm.createDirectory(at:partial,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:partial) }
        for result in results {
            if cancelled() { throw CancellationError() }
            guard let source = resultSources[result.id] else { throw TransportError.io("结果缓存缺失，无法保存完整工程") }
            try fm.copyItem(at:source,to:partial.appendingPathComponent(result.directoryName))
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        var document = self
        document.relativeSourcePath = relativePath(for: url)
        try encoder.encode(document).write(to:partial.appendingPathComponent("project.json"),options:.atomic)
        if cancelled() { throw CancellationError() }
        if fm.fileExists(atPath:url.path) {
            guard fm.fileExists(atPath:url.appendingPathComponent("project.json").path) else { throw TransportError.io("目标不是 VibraReveal 工程，不能覆盖") }
            _ = try fm.replaceItemAt(url,withItemAt:partial,backupItemName:nil,options:[])
        } else { try fm.moveItem(at:partial,to:url) }
    }
}
public struct SavedResult: Codable, Identifiable {
    public var id: UUID
    public let created: Date
    public let settings: AnalysisSettings
    public let report: OfflineReport
    public var timebase:SamplingQuality?=nil
    public var sourceSHA256: String?
    public var sourceTimestampsNS: [UInt64]?
    public var sourceOriginNS: UInt64?
    public var directoryName: String { "result-\(id.uuidString)" }
}

public final class CancellationToken {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func cancel() { lock.lock(); value = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func check() throws { if isCancelled { throw CancellationError() } }
}

/// Result frames are normalized Float32 analysis outputs, never original RAW.
/// The original compressed archive stays independent and untouched.
public final class ResultStore {
    public let directory: URL
    public let result: SavedResult
    public init(directory: URL, result: SavedResult) { self.directory = directory; self.result = result }
    public func pixels(at index: Int) throws -> [Float] {
        guard index >= 0, index < result.report.frameCount else { throw TransportError.invalid("结果帧超出范围") }
        let width = result.report.roi.width, height = result.report.roi.height
        let data = try Data(contentsOf:directory.appendingPathComponent("\(index).f32"))
        guard data.count == width*height*4 else { throw TransportError.invalid("结果缓存损坏，请重新处理") }
        var values = [Float](repeating:0,count:width*height)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to:$0) }
        guard values.allSatisfy(\.isFinite) else { throw TransportError.invalid("结果包含无效数值，请重新处理") }
        return values
    }
    public static func process(archive: IndexedArchive, settings: AnalysisSettings, parent: URL,
                               token: CancellationToken, progress: @escaping (String,Double) -> Void) throws -> ResultStore {
        try token.check()
        let start = settings.startFrame, end = settings.endFrame ?? archive.count-1
        guard start >= 0, end < archive.count, end-start >= 3 else { throw TransportError.invalid("处理区间至少包含 4 帧且位于素材范围内") }
        let id = UUID(), directory = parent.appendingPathComponent("result-\(id.uuidString)")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at:directory) } }
        let quality = archive.timing.quality(in:start...end)
        if settings.resampleTimebase != true && (quality.nominalOutliers > 0 || quality.sequenceGaps > 0) {
            throw BackendError.invalid("选区内有 \(quality.nominalOutliers) 个间隔偏离标称采样率 1%，缺少 \(quality.sequenceGaps) 帧。请在时间线选择连续区段，或对轻微抖动启用派生时间重采样。")
        }
        if settings.resampleTimebase == true && !quality.supportsLinearResampling {
            throw BackendError.invalid("选区包含序号缺口或时间间隔偏差超过 5%，请选择连续区段")
        }
        let effectiveFPS = settings.resampleTimebase == true ? quality.effectiveFPS : archive.info.fps
        let config = settings.configuration(fps:effectiveFPS)
        try config.validate()
        let roi = config.roi ?? Region(x:0,y:0,width:archive.info.width,height:archive.info.height)
        guard roi.x>=0,roi.y>=0,roi.width>0,roi.height>0,roi.x<=archive.info.width,roi.y<=archive.info.height,
              roi.width<=archive.info.width-roi.x,roi.height<=archive.info.height-roi.y else { throw BackendError.invalid("ROI 超出原始画面") }
        var width=roi.width,height=roi.height,phasePixels=0
        for _ in 0..<config.levels {
            if width==1 && height==1 { break };phasePixels+=width*height;width=max(1,width/2);height=max(1,height/2)
        }
        let frameCount=end-start+1
        let padding=Int(min(Double(frameCount-1),ceil(3*config.fps/config.lowHz)))
        let scratch=UInt64(frameCount)*UInt64(archive.info.stride*archive.info.height+phasePixels*8)
            + UInt64(frameCount+2*padding)*UInt64(phasePixels*4)
        let estimate=scratch+UInt64(frameCount)*UInt64(roi.width*roi.height*4)
        let free = (try FileManager.default.attributesOfFileSystem(forPath:parent.path)[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
        guard estimate < free, estimate < 16*1024*1024*1024 else { throw BackendError.resource("离线处理预估空间不足或超过 16 GiB 缓存预算，请缩短区间") }
        // Hash the very bytes passed to the analysis, including all frames outside
        // the selection and END. A concurrent path replacement cannot rebind this reader.
        let reader = try FrameReader(archiveURL:archive.url, hashArchive:true)
        var inputIndex = 0, outputIndex = 0
        let resampler=settings.resampleTimebase == true ? try UniformTimeResampler(fps:effectiveFPS):nil
        var derived:[InputFrame]=[]
        let magnifier = try OfflineMagnifier(configuration:config)
        let report = try magnifier.process(scratchDirectory:parent,measurementPoints:settings.points,
            cancelled:{token.isCancelled},progress:progress,readNext:{
                if !derived.isEmpty {return derived.removeFirst()}
                while let frame = try reader.readNext() {
                    try token.check(); defer { inputIndex += 1 }
                    if inputIndex >= start && inputIndex <= end {
                        if let resampler {
                            derived=try resampler.push(frame)
                            if !derived.isEmpty {return derived.removeFirst()}
                        } else {return frame}
                    }
                }
                guard reader.archiveSHA256 == archive.sha256 else {
                    throw TransportError.invalid("素材已更改，请重新关联或重新导入")
                }
                return nil
            },emit:{ frame in
                try token.check()
                try frame.pixels.withUnsafeBytes { try Data($0).write(to:directory.appendingPathComponent("\(outputIndex).f32")) }
                outputIndex += 1
            })
        var result = SavedResult(id:id,created:Date(),settings:settings,report:report)
        result.sourceSHA256 = archive.sha256
        if resampler != nil {
            result.timebase = quality
        } else if !settings.points.isEmpty {
            result.sourceTimestampsNS = Array(archive.timing.timestampsNS[start...end])
            result.sourceOriginNS = archive.firstTimestampNS
        }
        try JSONEncoder().encode(result).write(to:directory.appendingPathComponent("result.json"),options:.atomic)
        success = true
        return ResultStore(directory:directory,result:result)
    }
    public func exportCSV(to url: URL, provenance: AssetProvenance? = nil, sourceArchive: IndexedArchive? = nil, protection: ExportProtection = ExportProtection(), cancelled: () -> Bool = { false }) throws {
        if let expected = result.sourceSHA256, let sourceArchive, sourceArchive.sha256 != expected {
            throw TransportError.invalid("CSV 来源与分析结果不匹配")
        }
        let sources = [directory] + [sourceArchive?.url].compactMap { $0 }
        try AtomicExport.write(to:url,protection:protection.adding(sources),cancelled:cancelled) { temporary in
            guard FileManager.default.createFile(atPath:temporary.path,contents:nil) else {throw TransportError.io("无法创建 CSV 临时文件")}
            let output=try FileHandle(forWritingTo:temporary);defer{try? output.close()}
            func quoted(_ text:String) -> String { "\"" + text.replacingOccurrences(of:"\"",with:"\"\"") + "\"" }
            let sourceKind = quoted(provenance?.kind ?? "unknown")
            let sourceClock = quoted(provenance?.timing ?? "unknown")
            let experiment = quoted(provenance?.experimentName ?? "")
            let condition = quoted(provenance?.conditionNote ?? "")
            let exposure = provenance?.exposureLines.map(String.init) ?? ""
            var chunk="point_id,point_name,frame,time_s,source_frame,source_time_s,input_phase_rad,filtered_phase_rad,derived_time_s,interpolated,timebase_strategy,effective_fps,source_timestamp_ns,nominal_source_time_s,source_kind,source_clock,experiment_name,condition_note,exposure_lines\n"
            for measurement in result.report.measurements {
                let name = quoted(measurement.point.name)
                for i in measurement.input.indices {
                    if i % 1024 == 0, cancelled() {throw CancellationError()}
                    let sourceFrame=result.settings.startFrame+i,interpolated=result.timebase != nil
                    let sourceIndex=interpolated ? "":String(sourceFrame)
                    let stamp = interpolated ? nil : result.sourceTimestampsNS.flatMap { $0.indices.contains(i) ? $0[i] : nil }
                        ?? sourceArchive.flatMap { $0.timing.timestampsNS.indices.contains(sourceFrame) ? $0.timing.timestampsNS[sourceFrame] : nil }
                    let nominal = interpolated ? "" : String(Double(sourceFrame)/measurement.sampleRate)
                    let sourceTime: String
                    if !interpolated, let stamp, let origin = result.sourceOriginNS ?? sourceArchive?.firstTimestampNS, stamp >= origin {
                        sourceTime = String(Double(stamp-origin)/1e9)
                    } else {
                        // Legacy results lack exact recorded timestamps.
                        sourceTime = ""
                    }
                    let strategy=interpolated ? "linear_timestamp_resample":"original_uniform_samples"
                    let relativeTime=Double(i)/measurement.sampleRate
                    chunk += "\(measurement.id),\(name),\(i),\(relativeTime),\(sourceIndex),\(sourceTime),\(measurement.input[i]),\(measurement.filtered[i]),\(relativeTime),\(interpolated),\(strategy),\(measurement.sampleRate),\(stamp.map(String.init) ?? ""),\(nominal),\(sourceKind),\(sourceClock),\(experiment),\(condition),\(exposure)\n"
                    if chunk.utf8.count>=65536 {try output.write(contentsOf:Data(chunk.utf8));chunk.removeAll(keepingCapacity:true)}
                }
            }
            if !chunk.isEmpty {try output.write(contentsOf:Data(chunk.utf8))}
            try output.close()
        }
    }
}
