import Foundation
import VibraRevealTransport

do {
    var args = Array(CommandLine.arguments.dropFirst())
    if let i=args.firstIndex(of: "--usb") { args.insert("true", at: i+1) }
    if args.isEmpty || args == ["--help"] {
        print("vr-receive --usb [--timeout 30] [--output capture.vri]\nDevelopment-only TCP: vr-receive --host 192.168.77.1 [--port 5910] [--timeout 15] [--output capture.vri]\nWithout --output, validates and discards frames for transport benchmarking.\nManaged USB: --device-status true, --exposure LINES, --frames COUNT, --stop-after SECONDS\nReplay/validate: vr-receive --archive capture.vri")
    } else {
        var options: [String: String] = [:]
        let allowed: Set<String> = ["--usb", "--host", "--port", "--timeout", "--output", "--archive", "--device-status", "--exposure", "--frames", "--stop-after"]
        guard args.count % 2 == 0 else { throw TransportError.invalid("Options need values") }
        for i in stride(from: 0, to: args.count, by: 2) {
            guard allowed.contains(args[i]), options[args[i]] == nil else { throw TransportError.invalid("Unknown/duplicate option") }
            options[args[i]]=args[i+1]
        }
        var manager:USBDeviceManager?
        var captureID:UUID?
        if options["--device-status"] != nil || options["--exposure"] != nil || options["--frames"] != nil || options["--stop-after"] != nil {
            guard options["--usb"] == "true" else { throw TransportError.invalid("Device control requires --usb") }
            manager=try USBDeviceManager()
            if let value=options["--exposure"] {
                guard let exposure=Int(value) else { throw TransportError.invalid("Invalid exposure") }
                _=try manager!.setExposure(exposure)
            }
            if options["--output"] == nil {
                let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
                print(String(decoding:try encoder.encode(manager!.status()),as:UTF8.self));exit(0)
            }
            guard let frames=Int(options["--frames"] ?? "0"),frames>=0 else {throw TransportError.invalid("Invalid frames")}
            let id=UUID();captureID=id;_=try manager!.arm(captureID:id,frames:frames)
        }
        defer { if let manager,let captureID { _=try? manager.stop(captureID:captureID) } }
        let reader: FrameReader
        if let archive = options["--archive"] {
            guard options.count == 1 else { throw TransportError.invalid("--archive cannot be combined with network/output options") }
            reader = try FrameReader(archiveURL: URL(fileURLWithPath: archive))
        } else if options["--usb"] == "true" {
            guard options["--host"] == nil, options["--port"] == nil,
                  let timeout=Double(options["--timeout"] ?? "30") else { throw TransportError.invalid("Choose USB or TCP") }
            reader=try FrameReader(usbTimeout: timeout)
        } else {
            guard let host = options["--host"], let port = UInt16(options["--port"] ?? "5910"), port > 0,
                  let timeout = Double(options["--timeout"] ?? "15") else { throw TransportError.invalid("Invalid host/port/timeout") }
            reader = try FrameReader(host: host, port: port, timeout: timeout)
        }
        var stopWork:DispatchWorkItem?
        if let seconds=options["--stop-after"] {
            guard let delay=Double(seconds),delay.isFinite,delay>=0,let manager,let captureID else {throw TransportError.invalid("Invalid stop delay")}
            let work=DispatchWorkItem { do {_=try manager.stop(captureID:captureID)} catch { FileHandle.standardError.write(Data("stop error: \(error)\n".utf8)) } }
            stopWork=work;DispatchQueue.global().asyncAfter(deadline:.now()+delay,execute:work)
        }
        defer {stopWork?.cancel()}
        if let output = options["--output"] { try reader.record(to: URL(fileURLWithPath: output)) }
        else { while try reader.readNext() != nil {} }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(data: try encoder.encode(reader.statistics), encoding: .utf8)!)
        FileHandle.standardError.write(Data("payloadMBps=\(reader.statistics.payloadMBps)\n".utf8))
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8)); exit(1)
}
