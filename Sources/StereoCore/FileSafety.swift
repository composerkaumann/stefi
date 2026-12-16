import Foundation
import Darwin
import CryptoKit

public enum PublicationMethod: String, Sendable {
    case exclusiveRename = "exclusive rename"
    case hardLink = "exclusive hard link"
    case exclusiveCopy = "exclusive copy with SHA-256 verification"
}

/// Error codes are returned explicitly so tests can reproduce unsupported SMB
/// operations without changing the production path or relying on thread errno.
struct PublicationOperations {
    var rename: (URL, URL) -> Int32
    var link: (URL, URL) -> Int32
    var write: (Int32, UnsafeRawPointer, Int) -> Int
    var synchronize: (Int32) -> Int32 = { Darwin.fsync($0) }
    var closeOutput: (Int32) -> Int32 = { Darwin.close($0) }

    static let live = PublicationOperations(rename: { source, target in
        let result = source.path.withCString { src in
            target.path.withCString { dst in renamex_np(src, dst, UInt32(RENAME_EXCL)) }
        }
        return result == 0 ? 0 : errno
    }, link: { source, target in
        let result = source.path.withCString { src in
            target.path.withCString { dst in Darwin.link(src, dst) }
        }
        return result == 0 ? 0 : errno
    }, write: { Darwin.write($0, $1, $2) })
}

public enum FileSafety {
    public static func exists(_ url: URL) -> Bool {
        var info = stat()
        return url.path.withCString { lstat($0, &info) == 0 }
    }

    @discardableResult
    public static func publish(_ temporary: URL, to output: URL,
                               token: CancellationToken = CancellationToken(),
                               log: @escaping @Sendable (String) -> Void = { _ in }) throws -> PublicationMethod {
        try publish(temporary, to: output, token: token, log: log, operations: .live)
    }

    @discardableResult
    static func publish(_ temporary: URL, to output: URL, token: CancellationToken = CancellationToken(),
                        log: @escaping @Sendable (String) -> Void = { _ in },
                        operations: PublicationOperations) throws -> PublicationMethod {
        try token.check()
        let renameError = operations.rename(temporary, output)
        if renameError == 0 { return .exclusiveRename }
        if renameError == EEXIST { throw CleanupError.exists(output) }
        // Do not hide permission, disk or network failures behind a fallback.
        guard [ENOTSUP, ENOSYS, EINVAL, EXDEV].contains(renameError) else { throw failure(renameError) }

        try token.check()
        let linkError = operations.link(temporary, output)
        if linkError == 0 {
            log("Saved using an exclusive hard link (network-compatible).\n")
            return .hardLink
        }
        if linkError == EEXIST { throw CleanupError.exists(output) }
        guard [ENOTSUP, ENOSYS, EINVAL, EXDEV, EPERM].contains(linkError) else { throw failure(linkError) }

        log("Saving on this filesystem using exclusive creation; verifying copied bytes…\n")
        try exclusiveCopy(temporary, to: output, token: token, log: log, operations: operations)
        return .exclusiveCopy
    }

    /// The SMB fallback uses O_EXCL, never a check followed by an overwriting
    /// rename. No media is transferred to the Mac's local disk. The final name
    /// is visible during copying; a failed copy may leave a partial file.
    private static func exclusiveCopy(_ source: URL, to output: URL, token: CancellationToken,
                                      log: @escaping @Sendable (String) -> Void,
                                      operations: PublicationOperations) throws {
        try token.check()
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var sourceInfo = stat()
        guard fstat(input.fileDescriptor, &sourceInfo) == 0 else { throw failure(errno) }
        let fd = output.path.withCString { Darwin.open($0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o666)) }
        guard fd >= 0 else {
            let code = errno
            if code == EEXIST { throw CleanupError.exists(output) }
            throw failure(code)
        }
        var closed = false
        var complete = false
        defer {
            if !closed { _ = operations.closeOutput(fd) }
            // A pathname can be replaced between lstat and unlink.
            if !complete {
                log("Copy incomplete. Check for a partial file before retrying: \(output.path)\n")
            }
        }
        var identity = stat()
        guard fstat(fd, &identity) == 0 else { throw failure(errno) }
        // Reuse one allocation across copying and read-back, including the final short block.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 1024 * 1024, alignment: 64)
        defer { buffer.deallocate() }
        guard let base = buffer.baseAddress else { throw failure(ENOMEM) }
        func readBlock(_ descriptor: Int32) throws -> UnsafeRawBufferPointer {
            while true {
                try token.check()
                let count = Darwin.read(descriptor, base, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw failure(errno) }
                return UnsafeRawBufferPointer(start: base, count: count)
            }
        }
        var sourceHash = SHA256()
        var copied: Int64 = 0
        var lastUpdate = Date.distantPast
        while true {
            let block = try readBlock(input.fileDescriptor)
            if block.isEmpty { break }
            sourceHash.update(bufferPointer: block)
            var offset = 0
            while offset < block.count {
                try token.check()
                let count = operations.write(fd, base.advanced(by: offset), block.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw failure(count == 0 ? EIO : errno) }
                offset += count
            }
            copied += Int64(block.count)
            if Date().timeIntervalSince(lastUpdate) >= 1 {
                log("Saving output: \(ByteCountFormatter.string(fromByteCount: copied, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: sourceInfo.st_size, countStyle: .file))\n")
                lastUpdate = Date()
            }
        }
        guard copied == sourceInfo.st_size else { throw failure(EIO) }
        guard operations.synchronize(fd) == 0 else { throw failure(errno) }
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw failure(errno) }
        var outputHash = SHA256()
        var verified: Int64 = 0
        while true {
            let block = try readBlock(fd)
            if block.isEmpty { break }
            outputHash.update(bufferPointer: block)
            verified += Int64(block.count)
        }
        guard copied == verified, sourceHash.finalize() == outputHash.finalize() else {
            throw CleanupError.message("Saved output did not pass its byte-for-byte verification.")
        }
        try token.check()
        // Network filesystems can report deferred write errors on close.
        // Never retry close because the descriptor number can be reused.
        closed = true
        guard operations.closeOutput(fd) == 0 else { throw failure(errno) }
        try token.check()
        // The verified file may have been removed or renamed during the copy.
        var current = stat()
        guard output.path.withCString({ lstat($0, &current) }) == 0,
              current.st_dev == identity.st_dev, current.st_ino == identity.st_ino,
              current.st_size == verified else {
            throw CleanupError.message("Output was removed, resized or replaced during copying.")
        }
        complete = true
        log("Saved output verified byte-for-byte.\n")
    }

    private static func failure(_ code: Int32) -> CleanupError {
        .message("Could not safely publish output: \(String(cString: strerror(code))). Original untouched.")
    }
}
