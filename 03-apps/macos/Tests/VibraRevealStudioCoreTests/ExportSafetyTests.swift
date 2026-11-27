import XCTest
import Foundation
import AppKit
import PDFKit
import Darwin
import VibraRevealBackend
import VibraRevealTransport
@testable import VibraRevealStudioCore

final class ExportSafetyTests: XCTestCase {
    private func directory() throws -> URL {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:url) }
        return url
    }
    private func fixture(_ root:URL) throws -> IndexedArchive {
        var h=Data(repeating:0,count:80);h.replaceSubrange(0..<4,with:Data("VRI1".utf8))
        func put(_ offset:Int,_ value:Int,_ count:Int=4) {for i in 0..<count {h[offset+i]=UInt8(truncatingIfNeeded:value>>(8*i))}}
        put(4,1,2);put(6,1,2);put(16,16);put(20,16);put(24,16);put(28,8);put(48,120);put(52,1);put(68,16);put(72,16)
        let url=root.appendingPathComponent("source.vri"),writer=try CompressedArchiveWriter(to:url,info:FrameHeader(data:h))
        for i in 0..<4 {try writer.append(InputFrame(data:Data(repeating:UInt8(30+i*40),count:256),width:16,height:16,bytesPerRow:16,format:.gray8,sequence:UInt64(i),timestamp:Double(i)/120,captureTimestampNS:UInt64(i)*1_000_000_000/120))}
        try writer.finish();return try IndexedArchive(url:url)
    }
    private func result(_ root:URL) throws -> ResultStore {
        let report=try JSONDecoder().decode(OfflineReport.self,from:Data("""
        {"frameCount":4,"sampleRate":120,"lowHz":6,"highHz":10,"amplification":20,"sourceWidth":16,"sourceHeight":16,"roi":{"x":0,"y":0,"width":16,"height":16},"firstSequence":0,"firstTimestamp":0,"temporalFilter":"zeroPhase","paddingFramesPerEnd":3,"processingSeconds":0,"measurements":[]}
        """.utf8))
        return ResultStore(directory:root.appendingPathComponent("result"),result:SavedResult(id:UUID(),created:Date(),settings:AnalysisSettings(),report:report))
    }
    func testAllDerivedExportEntrypointsProtectSourceAndAliases() throws {
        let root=try directory(),archive=try fixture(root),before=try Data(contentsOf:archive.url),store=try result(root)
        let hard=root.appendingPathComponent("alias.png"),symbolic=root.appendingPathComponent("symbolic.pdf")
        XCTAssertEqual(Darwin.link(archive.url.path,hard.path),0)
        try FileManager.default.createSymbolicLink(at:symbolic,withDestinationURL:archive.url)
        let protection=ExportProtection([archive.url])
        for destination in [archive.url,hard,symbolic] {
            XCTAssertThrowsError(try StudioExporter.png(pixels:Array(repeating:0.5,count:256),width:16,height:16,to:destination,protection:protection))
            XCTAssertThrowsError(try StudioExporter.report(result:store,sourceName:"source.vri",to:destination,protection:protection))
            XCTAssertThrowsError(try store.exportCSV(to:destination,protection:protection))
            XCTAssertThrowsError(try StudioExporter.movie(result:store,to:destination,token:CancellationToken(),protection:protection))
            XCTAssertEqual(try Data(contentsOf:archive.url),before)
        }
        XCTAssertEqual(try IndexedArchive(url:archive.url).count,4)
    }
    func testProjectCacheDescendantsAndHardLinkOutsideTreeAreProtected() throws {
        let root=try directory(),package=root.appendingPathComponent("project.vrproject"),cache=root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at:package,withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true)
        let pixels=cache.appendingPathComponent("0.f32");try Data([1,2,3]).write(to:pixels)
        let hard=root.appendingPathComponent("outside.bin");XCTAssertEqual(Darwin.link(pixels.path,hard.path),0)
        let alias=root.appendingPathComponent("package-link");try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:package)
        let protection=ExportProtection([package,cache])
        for url in [package,package.appendingPathComponent("new.png"),alias.appendingPathComponent("new.png"),pixels,hard] {XCTAssertThrowsError(try protection.validate(url),url.path)}
        XCTAssertNoThrow(try protection.validate(root.appendingPathComponent("ordinary.png")))
    }
    func testAtomicReplacementFailureCancellationAndChangedDestination() throws {
        let root=try directory(),destination=root.appendingPathComponent("result.csv"),original=Data("old export".utf8)
        try original.write(to:destination)
        XCTAssertThrowsError(try AtomicExport.write(to:destination) {temporary in try Data([1]).write(to:temporary);throw CancellationError()})
        XCTAssertEqual(try Data(contentsOf:destination),original)
        var cancelled=false
        XCTAssertThrowsError(try AtomicExport.write(to:destination,cancelled:{cancelled}) {temporary in try Data([2]).write(to:temporary);cancelled=true})
        XCTAssertEqual(try Data(contentsOf:destination),original)
        XCTAssertThrowsError(try AtomicExport.write(to:destination) {temporary in
            try Data([3]).write(to:temporary)
            try FileManager.default.removeItem(at:destination);try Data("another writer".utf8).write(to:destination)
        })
        XCTAssertEqual(try Data(contentsOf:destination),Data("another writer".utf8))
        try AtomicExport.write(to:destination) {try Data("complete".utf8).write(to:$0)}
        XCTAssertEqual(try Data(contentsOf:destination),Data("complete".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.path),["result.csv"])
    }
    func testProtectionRecheckedBeforePublication() throws {
        let root=try directory(),source=root.appendingPathComponent("source.vri"),destination=root.appendingPathComponent("output.png")
        let original=Data("RAW".utf8);try original.write(to:source)
        XCTAssertThrowsError(try AtomicExport.write(to:destination,protection:ExportProtection([source])) {temporary in
            try Data([8]).write(to:temporary);XCTAssertEqual(Darwin.link(source.path,destination.path),0)
        })
        XCTAssertEqual(try Data(contentsOf:source),original)
        XCTAssertEqual(try Data(contentsOf:destination),original)
    }
    func testCancelledSaveBeforePublishRetainsExistingProjectAndCleansStaging() throws {
        let root=try directory(),archive=try fixture(root),url=root.appendingPathComponent("test.vrproject")
        let original=try ProjectDocument(title:"original",source:archive,settings:AnalysisSettings())
        try original.write(to:url,resultSources:[:])
        let bytes=try Data(contentsOf:url.appendingPathComponent("project.json"))
        var edited=original;edited.title="edited";var checks=0
        XCTAssertThrowsError(try edited.write(to:url,resultSources:[:],cancelled:{checks+=1;return checks==2})) {XCTAssertTrue($0 is CancellationError)}
        XCTAssertEqual(try Data(contentsOf:url.appendingPathComponent("project.json")),bytes)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:root.path).contains{$0.hasSuffix("partial")})
    }
    func testSnapshotReadsRequestedFrameIndependentlyOfLaterPlaybackRead() throws {
        let root=try directory(),archive=try fixture(root)
        let first=try DisplaySnapshot.load(archive:archive,result:nil,frameIndex:1)
        _=try DisplaySnapshot.load(archive:archive,result:nil,frameIndex:3)
        XCTAssertEqual(first.frameIndex,1);XCTAssertNil(first.resultID)
        XCTAssertEqual(first.original,Array(repeating:Float(70)/255,count:256))
        XCTAssertEqual(first.amplified,first.original)
        let png=root.appendingPathComponent("frame-1.png")
        try StudioExporter.png(pixels:first.original,width:first.width,height:first.height,to:png,protection:ExportProtection([archive.url]))
        let bitmap=try XCTUnwrap(NSBitmapImageRep(data:try Data(contentsOf:png)))
        XCTAssertEqual(bitmap.bitmapData?[0],70)
    }

    func testComparisonPNGKeepsBothColumnsAndCanToggleAnnotations() throws {
        let root = try directory(), width = 24, height = 18
        var original = [Float](repeating: 0, count: width * height)
        original[width] = 1
        let frame = DisplaySnapshot(frameIndex: 4, resultID: UUID(), width: width, height: height,
                                    original: original, amplified: [Float](repeating: 1, count: width * height))
        var settings = AnalysisSettings()
        settings.roi = Region(x: 4, y: 4, width: 9, height: 8)
        settings.points = [MeasurementPoint(name: "A", x: 13, y: 11)]
        func image(_ layout: FrameLayout, _ annotated: Bool) throws -> (CGImage, Data) {
            let url = root.appendingPathComponent(UUID().uuidString + ".png")
            let presentation = FramePresentation(frame, layout: layout, originalSettings: settings, resultSettings: settings, annotated: annotated)
            try StudioExporter.png(frame: presentation, to: url)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let data = try XCTUnwrap(image.dataProvider?.data) as Data
            return (image, data)
        }
        let (comparison, bytes) = try image(.comparison, false)
        XCTAssertEqual(comparison.width, 2 * width)
        XCTAssertEqual(comparison.height, height)
        let pixelSize = comparison.bitsPerPixel / 8
        XCTAssertEqual(bytes[0], 0)
        XCTAssertEqual(bytes[comparison.bytesPerRow], 255)
        XCTAssertEqual(bytes[pixelSize * width], 255)
        XCTAssertNotEqual(try image(.comparison, true).1, bytes)
        XCTAssertEqual(try image(.original, false).0.width, width)
        XCTAssertEqual(try image(.amplified, false).1.first, 255)
    }

    func testProvenanceSurvivesProjectAndProtectsExistingMetadata() throws {
        let root=try directory(), archive=try fixture(root)
        XCTAssertEqual(AssetProvenance.read(from: archive.url).kind, "unknown")
        let requested = Date(timeIntervalSince1970: 123_456)
        try AssetProvenance.writeCapture(to: archive.url, experimentName: "试验 A", conditionNote: "风扇低速", exposureLines: 135, recordRequestedAt: requested)
        let origin = AssetProvenance.read(from: archive.url)
        XCTAssertEqual(origin.exposureLines, 135)
        XCTAssertEqual(origin.recordRequestedAt, requested)
        XCTAssertEqual(origin.formatLabel(bits: 10), "USB 传感器 RAW10")
        XCTAssertThrowsError(try AssetProvenance.writeCapture(to: archive.url, experimentName: "B", conditionNote: "", exposureLines: nil))
        var document = try ProjectDocument(title: "试验", source: archive, settings: AnalysisSettings())
        document.provenance = origin
        let project = root.appendingPathComponent("capture.vrproject")
        try document.write(to: project, resultSources: [:])
        XCTAssertEqual(try ProjectDocument.read(from: project).provenance, origin)
        let sidecar = archive.url.appendingPathExtension("json")
        try Data(#"{"kind":"derived-video-grayscale8","source":"/a/test.mov","sensorRAW":false,"frames":4}"#.utf8).write(to: sidecar)
        let old = AssetProvenance.read(from: archive.url)
        XCTAssertEqual(old.formatLabel(bits: 8), "视频派生灰度 8 位")
        XCTAssertNil(old.sourceSHA256)
        let other = root.appendingPathComponent("other.vri")
        XCTAssertThrowsError(try old.publishArchive(to: other) { throw CancellationError() })
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathExtension("json").path))
    }

    func testResampledExportsIdentifyDerivedRowsAndPreserveStrictSourceColumns() throws {
        let root=try directory(),archive=try fixture(root),base=try result(root)
        let samples=[0.0,1,0,-1],spectrum=try SpectrumAnalyzer.analyze(samples:samples,fps:120)
        let point=MeasurementPoint(name:"P1",x:8,y:8)
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(base.result.report)) as? [String:Any])
        object["measurements"]=[["point":try JSONSerialization.jsonObject(with:JSONEncoder().encode(point)),
                                  "sampleRate":120,"unit":"rad","input":samples,"filtered":samples,
                                  "spectrum":try JSONSerialization.jsonObject(with:JSONEncoder().encode(spectrum)),
                                  "filteredSpectrum":try JSONSerialization.jsonObject(with:JSONEncoder().encode(spectrum))]]
        let report=try JSONDecoder().decode(OfflineReport.self,from:JSONSerialization.data(withJSONObject:object))
        var saved=SavedResult(id:UUID(),created:Date(),settings:AnalysisSettings(),report:report)
        let strict=ResultStore(directory:base.directory,result:saved),strictURL=root.appendingPathComponent("strict.csv")
        try strict.exportCSV(to:strictURL)
        let strictRow=try String(contentsOf:strictURL).split(separator:"\n")[1].split(separator:",",omittingEmptySubsequences:false)
        XCTAssertEqual(strictRow[4],"0");XCTAssertEqual(strictRow[5],"");XCTAssertEqual(strictRow[13],"0.0");XCTAssertEqual(strictRow[9],"false")
        let linkedURL=root.appendingPathComponent("linked-strict.csv")
        try strict.exportCSV(to:linkedURL,sourceArchive:archive)
        let linkedRow=try String(contentsOf:linkedURL).split(separator:"\n")[1].split(separator:",",omittingEmptySubsequences:false)
        XCTAssertEqual(linkedRow[5],"0.0");XCTAssertEqual(linkedRow[12],"0")
        saved.timebase=archive.samplingQuality
        let derived=ResultStore(directory:base.directory,result:saved),csv=root.appendingPathComponent("derived.csv")
        try derived.exportCSV(to:csv,sourceArchive:archive)
        let row=try String(contentsOf:csv).split(separator:"\n")[1].split(separator:",",omittingEmptySubsequences:false)
        XCTAssertEqual(row[4],"");XCTAssertEqual(row[5],"");XCTAssertEqual(row[9],"true")
        XCTAssertEqual(row[10],"linear_timestamp_resample");XCTAssertEqual(row[11],"120.0");XCTAssertEqual(row[12],"")
        let pdf=root.appendingPathComponent("derived.pdf")
        try StudioExporter.report(result:derived,sourceName:"source.vri",to:pdf)
        let text=try XCTUnwrap(PDFDocument(url:pdf)?.string)
        XCTAssertTrue(text.contains("派生时基"));XCTAssertTrue(text.contains("原始 RAW"))
        let snapshot = try DisplaySnapshot.load(archive: archive, result: nil, frameIndex: 1)
        var origin = AssetProvenance()
        origin.kind = "usb-sensor-raw"; origin.experimentName = "实验 A"; origin.conditionNote = "2400 rpm"; origin.exposureLines = 100
        let frame = FramePresentation(snapshot, layout: .comparison, originalSettings: saved.settings, resultSettings: saved.settings, annotated: true)
        let evidence = ReportEvidence(provenance: origin, sourceSHA256: archive.sha256, bitDepth: 8, quality: archive.samplingQuality, selectedQuality: archive.timing.quality(in: 0...3), frame: frame)
        let complete = root.appendingPathComponent("evidence.pdf")
        try StudioExporter.report(result: derived, sourceName: "source.vri", to: complete, evidence: evidence)
        let reportFile = try XCTUnwrap(PDFDocument(url: complete))
        XCTAssertTrue((2...3).contains(reportFile.pageCount))
        XCTAssertTrue(reportFile.page(at: reportFile.pageCount - 1)?.string?.contains("输入幅值谱") == true)
        for value in ["2400 rpm", "RAW8", "100", "全片采样质量", "处理区间采样质量", "输入相位", "输入幅值谱", "全谱主峰", "带内主峰"] {
            XCTAssertTrue(reportFile.string?.contains(value) == true, value)
        }
    }
}
