import Foundation
import Darwin

public enum SecureFileWriter {
    /// Atomically writes `data` to `url` with `0600` permissions from the moment of file creation,
    /// and ensures a dedicated parent directory has `0700` permissions.
    public static func writeAtomically(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()

        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [
                .posixPermissions: 0o700
            ])
        } else {
            tightenDirectoryPermissionsIfOwned(directory, fileManager: fm)
        }

        let tempURL = directory.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)", isDirectory: false)
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var moved = false
        var fdOpen = true
        defer {
            if fdOpen {
                close(fd)
            }
            if !moved {
                unlink(tempURL.path)
            }
        }

        if fchmod(fd, 0o600) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                totalWritten += written
            }
        }

        if fsync(fd) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        if close(fd) != 0 {
            fdOpen = false
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        fdOpen = false

        if rename(tempURL.path, url.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        moved = true
    }

    private static func tightenDirectoryPermissionsIfOwned(_ directory: URL, fileManager fm: FileManager) {
        let stdPath = directory.standardizedFileURL.path
        let tempPath = fm.temporaryDirectory.standardizedFileURL.path
        let excludedPaths: Set<String> = [
            "/",
            "/tmp",
            "/private/tmp",
            NSHomeDirectory(),
            tempPath
        ]
        guard !excludedPaths.contains(stdPath),
              directory.lastPathComponent != "Application Support" else {
            return
        }

        guard let attrs = try? fm.attributesOfItem(atPath: stdPath),
              let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value,
              ownerID == getuid(),
              let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue else {
            return
        }

        // Skip sticky-bit shared directories and skip if already 0700 or stricter.
        guard (perms & 0o1000) == 0, (perms & 0o077) != 0 else {
            return
        }

        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stdPath)
    }
}
