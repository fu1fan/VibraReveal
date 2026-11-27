import XCTest
import Foundation
import AVFoundation
import PDFKit
import VibraRevealBackend
import VibraRevealTransport
@testable import VibraRevealStudioCore

final class StudioCoreTests: XCTestCase {
    func testPendingSettingsDoNotRelabelGeneratedResults() {
        var generated=AnalysisSettings()
        generated.points=[MeasurementPoint(name:"P1",x:20,y:16)]
        var edited=generated
        edited.referencePoint=generated.points[0].id
        XCTAssertTrue(edited.matchesGeneratedResult(generated))
        edited.gain=25.5
        XCTAssertFalse(edited.matchesGeneratedResult(generated))
        XCTAssertEqual(generated.gain,20)
        edited=generated;edited.points[0].x=21
        XCTAssertFalse(edited.matchesGeneratedResult(generated))
        edited=generated;edited.endFrame=60
        XCTAssertFalse(edited.matchesGeneratedResult(generated))
    }
    func testSelectedRangeCSVRetainsSourceFrameOrigin() throws {
        let root=try directory(),archive=try fixture(root)
        var settings=AnalysisSettings();settings.startFrame=15;settings.endFrame=99
        settings.points=[MeasurementPoint(name:"P1",x:19,y:13)]
        let result=try ResultStore.process(archive:archive,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})
        let csv=root.appendingPathComponent("range.csv");try result.exportCSV(to:csv)
        let lines=try String(contentsOf:csv).split(separator:"\n")
        XCTAssertEqual(lines.count,86)
        XCTAssertTrue(lines[0].contains("source_frame,source_time_s"))
        let first=lines[1].split(separator:",")
        XCTAssertEqual(first[2],"0");XCTAssertEqual(first[4],"15");XCTAssertEqual(first[5],"0.125")
        let last=lines.last!.split(separator:",")
        XCTAssertEqual(last[4],"99");XCTAssertEqual(last[5],"0.825")
    }
    func testRelocateProjectAndSourceTogether() throws {
        let root = try directory()
        let experiment = root.appendingPathComponent("experiment")
        let projects = experiment.appendingPathComponent("projects")
        let inputs = experiment.appendingPathComponent("inputs")
        for folder in [projects, inputs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let source = try fixture(inputs)
        let document = try ProjectDocument(title: "test", source: source, settings: AnalysisSettings())
        try document.write(to: projects.appendingPathComponent("run.vrproject"), resultSources: [:])
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: experiment, to: moved)
        let package = moved.appendingPathComponent("projects/run.vrproject")
        let reopened = try ProjectDocument.read(from: package)
        let relocated = try XCTUnwrap(reopened.sourceCandidates(for: package).first)
        XCTAssertEqual(relocated.standardizedFileURL.path, moved.appendingPathComponent("inputs/moving.vri").standardizedFileURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: relocated.path)
        XCTAssertTrue(reopened.matches(try IndexedArchive(url: relocated)))
    }
    func testTimelineIntervalClampsCrossedAndOutOfBoundsHandles() {
        var settings=AnalysisSettings()
        settings.setInterval(frameCount:120,start:30,end:90)
        XCTAssertEqual(settings.startFrame,30);XCTAssertEqual(settings.endFrame,90)
        settings.setInterval(frameCount:120,start:100)
        XCTAssertEqual(settings.startFrame,90)
        settings.setInterval(frameCount:120,end:-20)
        XCTAssertEqual(settings.endFrame,90)
        settings.setInterval(frameCount:120,start:-30,end:999)
        XCTAssertEqual(settings.startFrame,0);XCTAssertEqual(settings.endFrame,119)
        settings.setInterval(frameCount:0)
        XCTAssertNil(settings.endFrame);XCTAssertEqual(settings.startFrame,0)
    }
    func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock { try FileManager.default.removeItem(at:url) }; return url
    }
    func fixture(_ root: URL) throws -> IndexedArchive {
        var h = Data(repeating:0,count:80); h.replaceSubrange(0..<4,with:Data("VRI1".utf8))
        func put(_ offset:Int,_ value:Int,_ count:Int = 4) { for i in 0..<count { h[offset+i] = UInt8(truncatingIfNeeded:value>>(8*i)) } }
        put(4,1,2);put(6,1,2);put(16,64);put(20,48);put(24,64);put(28,8);put(48,120);put(52,1);put(68,64);put(72,48)
        let url = root.appendingPathComponent("moving.vri"), writer = try CompressedArchiveWriter(to:url,info:FrameHeader(data:h))
        for i in 0..<120 {
            let shift = 0.3*sin(2 * .pi * 8 * Double(i)/120)
            var bytes = Data(count:64*48)
            for y in 0..<48 { for x in 0..<64 {
                bytes[y*64+x] = UInt8(max(0,min(255,128+60*sin((Double(x)-shift)*0.4)+30*cos(Double(y)*0.3))))
            } }
            try writer.append(InputFrame(data:bytes,width:64,height:48,bytesPerRow:64,format:.gray8,sequence:UInt64(i),
                                         timestamp:Double(i)/120,captureTimestampNS:UInt64(i)*1_000_000_000/120))
        }
        try writer.finish(); return try IndexedArchive(url:url)
    }
    func testRealMetalMultiPointGainIndependenceAndProjectReopen() throws {
        let root = try directory(), archive = try fixture(root)
        var settings = AnalysisSettings();settings.points = [MeasurementPoint(name:"轴承, A",x:22,y:20),MeasurementPoint(name:"参考",x:35,y:24)]
        settings.gain = 0; settings.endFrame = 119
        let zero = try ResultStore.process(archive:archive,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})
        settings.gain = 20
        let amplified = try ResultStore.process(archive:archive,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})
        XCTAssertEqual(amplified.result.report.measurements.count,2)
        for i in 0..<2 {
            let a = amplified.result.report.measurements[i], b = zero.result.report.measurements[i]
            XCTAssertEqual(a.unit,"rad");XCTAssertEqual(a.input,b.input);XCTAssertEqual(a.filtered,b.filtered)
            XCTAssertEqual(try XCTUnwrap(a.spectrum.peakFrequencyHz),8,accuracy:1.0)
        }
        XCTAssertNotEqual(try amplified.pixels(at:60),try zero.pixels(at:60))
        let projectURL = root.appendingPathComponent("run.vrproject")
        let project = try ProjectDocument(title:"校验",source:archive,settings:settings,results:[amplified.result],playhead:60)
        try project.write(to:projectURL,resultSources:[amplified.result.id:amplified.directory])
        let reopened = try ProjectDocument.read(from:projectURL)
        XCTAssertEqual(reopened.settings,settings);XCTAssertEqual(reopened.playhead,60)
        let store = ResultStore(directory:projectURL.appendingPathComponent(reopened.results[0].directoryName),result:reopened.results[0])
        XCTAssertEqual(try store.pixels(at:60),try amplified.pixels(at:60))
        let csv = root.appendingPathComponent("points.csv");try store.exportCSV(to:csv)
        XCTAssertTrue(try String(contentsOf:csv).contains("\"轴承, A\""))
        // Save an existing package without losing the result being copied from itself.
        try project.write(to:projectURL,resultSources:[amplified.result.id:store.directory])
        XCTAssertEqual(try ProjectDocument.read(from:projectURL).results.count,1)
    }
    func testMoviePNGAndReportExportsAreReadable() throws {
        let root=try directory(),archive=try fixture(root)
        var settings=AnalysisSettings();settings.points=[MeasurementPoint(name:"P1",x:22,y:20)]
        let store=try ResultStore.process(archive:archive,settings:settings,parent:root,token:CancellationToken(),progress:{_,_ in})
        let movie=root.appendingPathComponent("result.mov")
        try StudioExporter.movie(result:store,to:movie,token:CancellationToken())
        let asset=AVURLAsset(url:movie),reader=try AVAssetReader(asset:asset)
        let output=AVAssetReaderTrackOutput(track:try XCTUnwrap(asset.tracks(withMediaType:.video).first),outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        reader.add(output);XCTAssertTrue(reader.startReading());var count=0
        while output.copyNextSampleBuffer() != nil { count += 1 }
        XCTAssertEqual(count,120);XCTAssertEqual(reader.status,.completed)
        let imported=root.appendingPathComponent("reimport.vri")
        try MediaImporter.video(from:movie,to:imported,token:CancellationToken())
        let decoded=try IndexedArchive(url:imported)
        XCTAssertEqual(decoded.count,120);XCTAssertTrue(decoded.info.compressedArchive);XCTAssertTrue(decoded.info.syntheticTimestamps)
        XCTAssertEqual(decoded.info.fps,120,accuracy:0.01)
        let origin = AssetProvenance.read(from: imported)
        XCTAssertEqual(origin.kind, "derived-video-grayscale8")
        XCTAssertEqual(origin.sourceSHA256, try AssetProvenance.digest(of: movie, token: CancellationToken()))
        XCTAssertEqual(origin.sensorRAW, false)
        let png=root.appendingPathComponent("frame.png")
        try StudioExporter.png(pixels:store.pixels(at:30),width:64,height:48,to:png)
        XCTAssertNotNil(NSImage(contentsOf:png))
        let pdf=root.appendingPathComponent("report.pdf")
        try StudioExporter.report(result:store,sourceName:"moving.vri",to:pdf)
        let document=try XCTUnwrap(PDFDocument(url:pdf));XCTAssertEqual(document.pageCount,1)
        XCTAssertTrue(document.string?.contains("rad") == true)
        if let evidence=ProcessInfo.processInfo.environment["VR_STUDIO_TEST_ARTIFACTS"] {
            let target=URL(fileURLWithPath:evidence)
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
            let snapshot = try DisplaySnapshot.load(archive: archive, result: store, frameIndex: 30)
            let frame = FramePresentation(snapshot, layout: .comparison, originalSettings: store.result.settings,
                                          resultSettings: store.result.settings, annotated: true)
            let comparison = root.appendingPathComponent("comparison.png")
            try StudioExporter.png(frame: frame, to: comparison)
            let evidencePDF = root.appendingPathComponent("analysis.pdf")
            let context = ReportEvidence(provenance: AssetProvenance(), sourceSHA256: archive.sha256, bitDepth: archive.info.bits,
                                         quality: archive.samplingQuality, selectedQuality: archive.timing.quality(in: 0...(archive.count - 1)), frame: frame)
            try StudioExporter.report(result: store, sourceName: archive.url.lastPathComponent, to: evidencePDF, evidence: context)
            for file in [archive.url,movie,png,pdf,comparison,evidencePDF] {
                let destination=target.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath:destination.path) { try FileManager.default.copyItem(at:file,to:destination) }
            }
        }
    }
    func testCancelDuringFilteringCleansResultAndScratch() throws {
        let root = try directory(), archive = try fixture(root), token = CancellationToken()
        XCTAssertThrowsError(try ResultStore.process(archive:archive,settings:AnalysisSettings(),parent:root,token:token,progress:{ stage,_ in
            if stage == "正向滤波" { token.cancel() }
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:root.path),["moving.vri"])
    }
    func testRelativePhaseKnownQuadratureAndInsufficientSignal() throws {
        let a = (0..<240).map { sin(2 * Double.pi * 8 * Double($0)/120) }
        let b = (0..<240).map { cos(2 * Double.pi * 8 * Double($0)/120) }
        let value = try PhaseComparison.compare(reference:a,response:b,fps:120,frequencyHz:8)
        XCTAssertEqual(value.radians,.pi/2,accuracy:1e-10)
        XCTAssertEqual(value.responseAmplitude,1,accuracy:1e-10)
        XCTAssertThrowsError(try PhaseComparison.compare(reference:Array(repeating:0,count:240),response:b,fps:120,frequencyHz:8))
    }
}
