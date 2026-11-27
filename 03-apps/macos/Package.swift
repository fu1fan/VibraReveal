// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Ignore Finder sync copies without deleting or compiling user files.
func syncCopies(_ path: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: "\(URL(fileURLWithPath: #filePath).deletingLastPathComponent().path)/\(path)"))?.filter { $0.contains(" 2.") } ?? []
}

let package = Package(
    name: "VibraReveal",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "VibraRevealBackend", targets: ["VibraRevealBackend"]),
        .executable(name: "vibrareveal", targets: ["vibrareveal"]),
        .library(name: "VibraRevealTransport", targets: ["VibraRevealTransport"]),
        .executable(name: "vr-receive", targets: ["vr-receive"]),
        .executable(name: "VibraRevealStudio", targets: ["VibraRevealStudio"])
    ],
    dependencies: [.package(path: "../raw-codec")],
    targets: [
        .target(name: "VibraRevealBackend", exclude: syncCopies("Sources/VibraRevealBackend"), resources: [.copy("Resources/Motion.metal")]),
        .systemLibrary(name: "CLibUSB", pkgConfig: "libusb-1.0", providers: [.brew(["libusb"])]),
        .target(name: "CVRBulk", dependencies: ["CLibUSB"], exclude: syncCopies("Sources/CVRBulk"), publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation"), .linkedFramework("Security"), .linkedLibrary("objc")]),
        .target(name: "VibraRevealTransport", dependencies: ["VibraRevealBackend", "CVRBulk", .product(name: "CVRRawCodec", package: "raw-codec")], exclude: syncCopies("Sources/VibraRevealTransport")),
        .executableTarget(name: "vr-receive", dependencies: ["VibraRevealTransport"], exclude: syncCopies("Sources/vr-receive")),
        .executableTarget(name: "vibrareveal", dependencies: ["VibraRevealBackend", "VibraRevealTransport"], exclude: syncCopies("Sources/vibrareveal")),
        .target(name: "VibraRevealStudioCore", dependencies: ["VibraRevealBackend", "VibraRevealTransport"]),
        .executableTarget(name: "VibraRevealStudio", dependencies: ["VibraRevealStudioCore", "VibraRevealBackend", "VibraRevealTransport"]),
        .testTarget(name: "VibraRevealTransportTests", dependencies: ["VibraRevealTransport", .product(name: "CVRRawCodec", package: "raw-codec")], exclude: syncCopies("Tests/VibraRevealTransportTests")),
        .testTarget(name: "VibraRevealStudioCoreTests", dependencies: ["VibraRevealStudioCore"]),
        .testTarget(name: "VibraRevealBackendTests", dependencies: ["VibraRevealBackend"], exclude: syncCopies("Tests/VibraRevealBackendTests"))
    ],
    cxxLanguageStandard: .cxx17
)
