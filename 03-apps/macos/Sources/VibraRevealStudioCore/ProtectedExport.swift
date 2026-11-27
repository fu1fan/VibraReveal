import Foundation
import Darwin
import VibraRevealTransport

private struct FileIdentity: Hashable {
    let device: Int32
    let inode: UInt64
    init?(_ url: URL) {
        var info = stat()
        guard Darwin.fstatat(AT_FDCWD, url.path, &info, 0) == 0 else { return nil }
        device = info.st_dev; inode = info.st_ino
    }
}

private struct FileVersion: Equatable {
    let device: Int32, inode: UInt64, size: Int64
    let modifiedSeconds: Int, modifiedNanoseconds: Int, changedSeconds: Int, changedNanoseconds: Int
    init?(_ url: URL) {
        var info=stat()
        guard Darwin.fstatat(AT_FDCWD,url.path,&info,AT_SYMLINK_NOFOLLOW)==0 else{return nil}
        device=info.st_dev;inode=info.st_ino;size=info.st_size
        modifiedSeconds=info.st_mtimespec.tv_sec;modifiedNanoseconds=info.st_mtimespec.tv_nsec
        changedSeconds=info.st_ctimespec.tv_sec;changedNanoseconds=info.st_ctimespec.tv_nsec
    }
}

/// Protects live inputs and complete project/cache trees, including file aliases.
/// Capture this policy with the export request; validation runs on its worker.
public struct ExportProtection {
    private var roots: [URL]
    private var originalIdentities: Set<FileIdentity>
    public init(_ protectedURLs: [URL] = []) {
        roots = protectedURLs
        originalIdentities = Set(protectedURLs.compactMap(FileIdentity.init))
    }
    public func adding(_ protectedURLs: [URL]) -> ExportProtection {
        var result=self;result.roots += protectedURLs
        result.originalIdentities.formUnion(protectedURLs.compactMap(FileIdentity.init))
        return result
    }
    public func validate(_ destination: URL) throws {
        let candidate = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let candidateID = FileIdentity(destination)
        // Foundation does not always resolve a directory symlink when the final
        // export leaf does not exist. Compare every existing parent identity too.
        var ancestors=Set<FileIdentity>(),parent=destination.deletingLastPathComponent()
        while parent.path != "/" {
            if let identity=FileIdentity(parent) {ancestors.insert(identity)}
            let next=parent.deletingLastPathComponent()
            if next.path==parent.path {break};parent=next
        }
        var protectedIDs = originalIdentities
        for root in roots {
            let canonical = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard candidate != canonical, !candidate.hasPrefix(canonical + "/") else {
                throw TransportError.invalid("不能覆盖正在使用的源录像、工程或结果缓存；请选择其他导出位置")
            }
            if let identity = FileIdentity(root) { protectedIDs.insert(identity) }
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue,
               let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let file as URL in files {
                    if let identity = FileIdentity(file) { protectedIDs.insert(identity) }
                }
            }
        }
        if candidateID.map({protectedIDs.contains($0)}) == true || !ancestors.isDisjoint(with:protectedIDs) {
            throw TransportError.invalid("导出目标与受保护的源录像、工程或缓存是同一文件；请选择其他位置")
        }
    }
}

/// Sibling staging plus atomic rename: failures/cancellation never truncate an
/// existing export. A destination changed by another writer is not overwritten.
public enum AtomicExport {
    public static func write(to destination: URL, protection: ExportProtection = ExportProtection(),
                             cancelled: () -> Bool = { false },
                             create: (URL) throws -> Void) throws {
        try protection.validate(destination)
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard !fm.fileExists(atPath: destination.path, isDirectory: &directory) || !directory.boolValue else {
            throw TransportError.invalid("导出目标必须是文件")
        }
        let original = FileVersion(destination)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".vr-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(destination.lastPathComponent)
        if cancelled() { throw CancellationError() }
        try create(temporary)
        if cancelled() { throw CancellationError() }
        let handle = try FileHandle(forWritingTo: temporary)
        do { try handle.synchronize(); try handle.close() } catch { try? handle.close(); throw error }
        try protection.validate(destination)
        guard FileVersion(destination) == original else {
            throw TransportError.io("导出目标在操作期间已变化，未覆盖现有文件")
        }
        if cancelled() { throw CancellationError() }
        guard Darwin.rename(temporary.path, destination.path) == 0 else {
            throw TransportError.io("无法发布导出文件：\(String(cString: strerror(errno)))")
        }
    }
}
