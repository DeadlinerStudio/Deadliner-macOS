import Foundation
import Darwin
import Shared

/// 本机备份文件：内容由 Core 的 `BackupService.export()` 生成（完整快照，与其他客户端同一格式），
/// 导入由 `BackupService.restore()` 完成（整库替换）。
struct LocalBackup {
    enum ImportError: LocalizedError, Equatable {
        case notBackup
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .notBackup: String(localized: "这不是 Deadliner 的备份文件。")
            case .rejected(let detail): String(localized: "备份文件无法导入：\(detail)")
            }
        }
    }

    let database: DeadlinerDatabase

    /// 默认文件名，例如 `Deadliner-备份-20261101-1530.json`。
    static func suggestedFileName(prefix: String = String(localized: "Deadliner-备份"), now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "\(prefix)-\(formatter.string(from: now)).json"
    }

    /// 导入前自动保存当前数据的位置。
    static func defaultSafetyDirectory() throws -> URL {
        let directory = try AppPaths.applicationSupportDirectory().appendingPathComponent("local-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func export(to url: URL) throws {
        try BackupFile.export(Data(database.backups.export().utf8), to: url)
    }

    /// 粗略确认是 Deadliner 备份（顶层含 `snapshot` 对象），用于在确认框之前挡住选错的文件。
    /// 完整校验由 Core 在导入时完成。
    static func check(_ data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["snapshot"] is [String: Any],
              let raw = String(data: data, encoding: .utf8) else { throw ImportError.notBackup }
        return raw
    }

    /// 先把当前数据导出到 `safetyDirectory`，再用备份替换本机数据。返回自动备份的位置。
    /// Core 拒绝文件时本机数据不变（替换在一个事务中完成）。
    @discardableResult
    func restore(_ raw: String, safetyDirectory: URL) throws -> URL {
        let name = Self.suggestedFileName(prefix: String(localized: "导入前自动备份"))
        let safety = try BackupFile.saveNew(Data(database.backups.export().utf8), in: safetyDirectory, name: name)
        do {
            try database.backups.restore(raw: raw)
        } catch {
            // Core 的说明是英文（例如 "Unsupported backup format"），原样附在后面便于排查。
            throw ImportError.rejected(error.localizedDescription)
        }
        return safety
    }
}

/// 自动生成的恢复点不能像用户在保存面板中明确选择的导出文件那样被替换。
/// 在同一目录写好内容后再移动，已有文件（包括同一秒的恢复点）永远不会被覆盖。
enum BackupFile {
    /// Start private, even while the plaintext JSON is being written.
    private static func writePrivate(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// The sandbox grants access to the chosen document, not arbitrary siblings in its parent.
    static func export(_ data: Data, to destination: URL) throws {
        let manager = FileManager.default
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: staging) }
        let temp = staging.appendingPathComponent(UUID().uuidString)
        try writePrivate(data, to: temp)
        if manager.fileExists(atPath: destination.path) {
            let attributes = try manager.attributesOfItem(atPath: destination.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            _ = try manager.replaceItemAt(destination, withItemAt: temp, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: temp, to: destination)
        }
    }

    static func saveNew(_ data: Data, in directory: URL, name: String) throws -> URL {
        let manager = FileManager.default
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        let requested = directory.appendingPathComponent(name)
        let destination = requested.deletingPathExtension()
            .appendingPathExtension(UUID().uuidString)
            .appendingPathExtension(requested.pathExtension)
        try writePrivate(data, to: staging)
        defer { try? manager.removeItem(at: staging) }
        try manager.moveItem(at: staging, to: destination)
        return destination
    }
}
