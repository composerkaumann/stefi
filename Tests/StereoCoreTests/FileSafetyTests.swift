import XCTest
import Darwin
import Testing
@testable import StereoCore

final class FileSafetyTests: XCTestCase {
    var root: URL!
    var temporary: URL { root.appendingPathComponent("verified.tmp") }
    var output: URL { root.appendingPathComponent("Film's [test].st.mkv") }
    var copyOperations: PublicationOperations {
        PublicationOperations(rename: { _, _ in ENOTSUP }, link: { _, _ in ENOTSUP }, write: PublicationOperations.live.write)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("stefi-publish-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testUnsupportedRenameFallsBackToHardLink() throws {
        try Data("verified".utf8).write(to: temporary)
        var operations = PublicationOperations.live
        operations.rename = { _, _ in ENOTSUP }
        XCTAssertEqual(try FileSafety.publish(temporary, to: output, operations: operations), .hardLink)
        XCTAssertEqual(try Data(contentsOf: output), try Data(contentsOf: temporary))
    }

    func testUnsupportedRenameAndLinkCopyAndVerifyBinaryData() throws {
        let data = Data((0..<(4 * 1024 * 1024 + 137)).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: temporary)
        XCTAssertEqual(try FileSafety.publish(temporary, to: output, operations: copyOperations), .exclusiveCopy)
        XCTAssertEqual(try Data(contentsOf: output), data)
        XCTAssertEqual(try Data(contentsOf: temporary), data)
    }

    func testCopyFallbackNeverReplacesAnExistingFileOrDanglingSymlink() throws {
        try Data("new".utf8).write(to: temporary)
        try Data("existing".utf8).write(to: output)
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: copyOperations))
        XCTAssertEqual(try String(contentsOf: output), "existing")
        let symlink = root.appendingPathComponent("dangling.st.mkv")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: root.appendingPathComponent("missing").path)
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: symlink, operations: copyOperations))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: symlink.path), root.appendingPathComponent("missing").path)
        XCTAssertEqual(try String(contentsOf: temporary), "new")
    }

    func testOutputCreatedDuringFallbackIsProtected() throws {
        try Data("verified".utf8).write(to: temporary)
        var operations = copyOperations
        operations.link = { _, target in
            do { try Data("another writer".utf8).write(to: target) } catch { return EIO }
            return ENOTSUP
        }
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: operations))
        XCTAssertEqual(try String(contentsOf: output), "another writer")
    }

    func testShortWritesAreCompleted() throws {
        let data = Data(repeating: 0xa5, count: 130_000)
        try data.write(to: temporary)
        var operations = copyOperations
        operations.write = { Darwin.write($0, $1, min(4093, $2)) }
        try FileSafety.publish(temporary, to: output, operations: operations)
        XCTAssertEqual(try Data(contentsOf: output), data)
    }

    func testWriteFailureLeavesPartialOutputAndKeepsVerifiedSource() throws {
        try Data("verified".utf8).write(to: temporary)
        var operations = copyOperations
        operations.write = { _, _, _ in errno = ENOSPC; return -1 }
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: operations))
        XCTAssertTrue(FileSafety.exists(output))
        XCTAssertEqual(try String(contentsOf: temporary), "verified")
    }

    func testCancellationDuringCopyLeavesPartialOutput() throws {
        let data = Data(repeating: 1, count: 130_000)
        try data.write(to: temporary)
        let token = CancellationToken()
        var operations = copyOperations
        operations.write = { fd, buffer, count in
            let written = Darwin.write(fd, buffer, min(4093, count))
            token.cancel()
            return written
        }
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, token: token, operations: operations))
        XCTAssertTrue(FileSafety.exists(output))
        XCTAssertEqual(try Data(contentsOf: temporary), data)
    }

    func testFailedCopyDoesNotRemoveAnotherWritersReplacement() throws {
        try Data("verified".utf8).write(to: temporary)
        let other = root.appendingPathComponent("other")
        try Data("replacement".utf8).write(to: other)
        var operations = copyOperations
        operations.write = { _, _, _ in
            _ = other.path.withCString { src in self.output.path.withCString { Darwin.rename(src, $0) } }
            errno = EIO
            return -1
        }
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: operations))
        XCTAssertEqual(try String(contentsOf: output), "replacement")
        XCTAssertEqual(try String(contentsOf: temporary), "verified")
    }

    func testPermissionFailureDoesNotAttemptFallback() throws {
        try Data("verified".utf8).write(to: temporary)
        let operations = PublicationOperations(rename: { _, _ in EACCES }, link: { _, _ in
            XCTFail("Permission failures must not be hidden")
            return 0
        }, write: PublicationOperations.live.write)
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: operations))
        XCTAssertFalse(FileSafety.exists(output))
    }

    func testCorruptedCopyFailsHashVerificationAndKeepsVerifiedSource() throws {
        let data = Data("correct verified data".utf8)
        try data.write(to: temporary)
        var operations = copyOperations
        operations.write = { fd, _, count in
            Data(repeating: 0, count: count).withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        }
        XCTAssertThrowsError(try FileSafety.publish(temporary, to: output, operations: operations)) { error in
            XCTAssertTrue(error.localizedDescription.contains("byte-for-byte verification"))
        }
        XCTAssertTrue(FileSafety.exists(output))
        XCTAssertEqual(try Data(contentsOf: temporary), data)
    }

    /// Opt in on an already-mounted share. Writes and deletes only a uniquely
    /// created test directory, never any existing media or other share files.
    func testOnMountedSMBShare() throws {
        guard let path = ProcessInfo.processInfo.environment["STEFI_SMB_TEST_ROOT"] else {
            throw XCTSkip("Set STEFI_SMB_TEST_ROOT to an existing mounted SMB directory for the real-share test")
        }
        let shareTest = URL(fileURLWithPath: path).appendingPathComponent(".stefi-publish-test-\(UUID())")
        try FileManager.default.createDirectory(at: shareTest, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: shareTest) }
        let source = shareTest.appendingPathComponent("verified.mkv")
        let target = shareTest.appendingPathComponent("Film.st.mkv")
        let data = Data(repeating: 0x5a, count: 1024 * 1024 + 137)
        try data.write(to: source)
        // Observe the old implementation's exact result, then exercise the real
        // automatic fallback and an explicitly forced exclusive-copy path.
        let renameError = PublicationOperations.live.rename(source, shareTest.appendingPathComponent("rename-probe"))
        print("SMB rename-excl probe errno: \(renameError)")
        if renameError == 0 { try data.write(to: source) }
        let method = try FileSafety.publish(source, to: target)
        print("SMB actual publication method: \(method.rawValue)")
        XCTAssertEqual(try Data(contentsOf: target), data)
        if !FileSafety.exists(source) { try data.write(to: source) }
        XCTAssertThrowsError(try FileSafety.publish(source, to: target))
        XCTAssertEqual(try Data(contentsOf: target), data)
        let forcedCopy = shareTest.appendingPathComponent("copy.st.mkv")
        XCTAssertEqual(try FileSafety.publish(source, to: forcedCopy, operations: copyOperations), .exclusiveCopy)
        XCTAssertEqual(try Data(contentsOf: forcedCopy), data)
        let failedCopy = shareTest.appendingPathComponent("cancelled.st.mkv")
        let token = CancellationToken()
        var cancelled = copyOperations
        cancelled.write = { fd, buffer, count in
            let result = Darwin.write(fd, buffer, min(4093, count))
            token.cancel()
            return result
        }
        XCTAssertThrowsError(try FileSafety.publish(source, to: failedCopy, token: token, operations: cancelled))
        XCTAssertTrue(FileSafety.exists(failedCopy))
        XCTAssertEqual(try Data(contentsOf: source), data)
    }
}

@Test func replacementDuringSuccessfulWriteFailsPublication() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    let output = root.appendingPathComponent("output")
    let original = Data("verified".utf8)
    let replacement = Data("replacement".utf8)
    try original.write(to: source)
    let operations = PublicationOperations(rename: { _, _ in ENOTSUP }, link: { _, _ in ENOTSUP }) { fd, bytes, count in
        do { try replacement.write(to: output, options: .atomic) } catch { return -1 }
        return Darwin.write(fd, bytes, count)
    }
    #expect(throws: CleanupError.self) {
        try FileSafety.publish(source, to: output, operations: operations)
    }
    #expect(try Data(contentsOf: output) == replacement)
    #expect(try Data(contentsOf: source) == original)
}

private enum NetworkFailure: CaseIterable {
    case rename, link, write, synchronize, close
}

@Test(arguments: NetworkFailure.allCases)
private func networkFailuresNeverReportSuccessfulPublication(_ stage: NetworkFailure) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("verified")
    let output = root.appendingPathComponent("output")
    let data = Data(repeating: 42, count: 8192)
    try data.write(to: source)
    var operations = PublicationOperations.live
    operations.rename = { _, _ in stage == .rename ? ENETDOWN : ENOTSUP }
    operations.link = { _, _ in stage == .link ? ETIMEDOUT : ENOTSUP }
    switch stage {
    case .rename, .link:
        break
    case .write:
        operations.write = { fd, bytes, count in
            if count == data.count { return Darwin.write(fd, bytes, 1024) }
            errno = ECONNRESET
            return -1
        }
    case .synchronize:
        operations.synchronize = { _ in errno = EIO; return -1 }
    case .close:
        operations.closeOutput = { fd in
            _ = Darwin.close(fd)
            errno = EIO
            return -1
        }
    }
    #expect(throws: CleanupError.self) {
        try FileSafety.publish(source, to: output, operations: operations)
    }
    #expect(try Data(contentsOf: source) == data)
    if stage == .rename || stage == .link {
        #expect(!FileSafety.exists(output))
    } else {
        let partial = try Data(contentsOf: output)
        #expect(partial.count == (stage == .write ? 1024 : data.count))
        #expect(throws: CleanupError.self) { try FileSafety.publish(source, to: output) }
        #expect(try Data(contentsOf: output) == partial)
    }
}

@Test func cancellationWhileRenameIsPendingStopsFallback() throws {
    let token = CancellationToken()
    var operations = PublicationOperations.live
    operations.rename = { _, _ in token.cancel(); return ENOTSUP }
    operations.link = { _, _ in Issue.record("Link attempted after cancellation"); return EIO }
    let root = FileManager.default.temporaryDirectory
    #expect(throws: CleanupError.self) {
        try FileSafety.publish(root.appendingPathComponent(UUID().uuidString),
                               to: root.appendingPathComponent(UUID().uuidString),
                               token: token, operations: operations)
    }
}
