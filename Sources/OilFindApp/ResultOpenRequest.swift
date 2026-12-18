import Foundation

// Workspace replies can arrive concurrently, even before the last submission.
// The lock protects both counters. Only the final reply schedules UI work.
final class ResultOpenRequest: @unchecked Sendable {
    typealias Submit = @Sendable (URL, @escaping @Sendable (Bool) -> Void) -> Void
    typealias IsCurrent = @MainActor @Sendable (Int) -> Bool
    typealias Completion = @MainActor @Sendable (Int) -> Void

    private let lock = NSLock()
    private var remaining: Int
    private var failures = 0
    private let completion: Completion

    private init(count: Int, completion: @escaping Completion) {
        remaining = count
        self.completion = completion
    }

    static func open(_ paths: [String], isCurrent: @escaping IsCurrent, using submit: @escaping Submit,
                     completion: @escaping Completion) {
        guard !paths.isEmpty else { DispatchQueue.main.async { completion(0) }; return }
        let request = ResultOpenRequest(count: paths.count, completion: completion)
        DispatchQueue.global(qos: .userInitiated).async {
            for (index, path) in paths.enumerated() {
                var directory: ObjCBool = false
                // A slow stat can outlive a volume or an app catalog entry. Only
                // the worker waits for the main thread's in-memory identity check.
                guard FileManager.default.fileExists(atPath: path, isDirectory: &directory),
                      DispatchQueue.main.sync(execute: { isCurrent(index) }) else {
                    request.finished(false)
                    continue
                }
                // Supplying the directory flag avoids another filesystem lookup.
                let url = URL(fileURLWithPath: path, isDirectory: directory.boolValue)
                submit(url) { request.finished($0) }
            }
        }
    }

    private func finished(_ success: Bool) {
        lock.lock()
        if !success { failures += 1 }
        remaining -= 1
        let result = remaining == 0 ? failures : nil
        lock.unlock()
        if let result { DispatchQueue.main.async { [completion] in completion(result) } }
    }
}
