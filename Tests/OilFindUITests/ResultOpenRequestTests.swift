import Foundation
import XCTest
@testable import OilFindApp

final class ResultOpenRequestTests: XCTestCase {
    func testBlockedOpenDoesNotBlockMainOrAnotherRequest() {
        let path = FileManager.default.temporaryDirectory.path
        let blocked = expectation(description: "First request reached the opener")
        let released = expectation(description: "First request finished")
        let other = expectation(description: "Another request finished while the first was held")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        ResultOpenRequest.open([path], isCurrent: { _ in true }, using: { url, finish in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertTrue(url.hasDirectoryPath)
            blocked.fulfill()
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
            finish(true)
        }) { failures in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(failures, 0)
            released.fulfill()
        }
        wait(for: [blocked], timeout: 2)
        ResultOpenRequest.open([path], isCurrent: { _ in true }, using: { _, finish in finish(false) }) { failures in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(failures, 1)
            other.fulfill()
        }
        wait(for: [other], timeout: 2)
        gate.signal()
        wait(for: [released], timeout: 2)
    }

    func testMissingPathsAndConcurrentRepliesProduceOneSummary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("one file.txt")
        try Data().write(to: file)
        let missing = root.appendingPathComponent("missing.txt")
        let done = expectation(description: "All outcomes counted")
        let submitted = expectation(description: "Only existing items submitted")
        submitted.expectedFulfillmentCount = 64
        let paths = Array(repeating: [root.path, missing.path, file.path, root.path], count: 32).flatMap { $0 }
        ResultOpenRequest.open(paths, isCurrent: { index in
            XCTAssertTrue(Thread.isMainThread)
            return index % 4 != 3 // This source was withdrawn while the request was queued.
        }, using: { url, finish in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertNotEqual(url.path, missing.path)
            XCTAssertEqual(url.hasDirectoryPath, url.path == root.path)
            submitted.fulfill()
            DispatchQueue.global().async { finish(url.hasDirectoryPath) }
        }) { failures in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(failures, 96)
            done.fulfill()
        }
        wait(for: [submitted, done], timeout: 3, enforceOrder: true)
    }
}
