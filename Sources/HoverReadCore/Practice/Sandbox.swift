import Foundation

/// Runs a program that isn't trusted: no network, no other programs, no reading your files, writes only to
/// its own folder, and killed when it takes too long or too much memory. Uses macOS's `sandbox-exec`.
public enum Sandbox {
    public enum Stop: String, Codable, Sendable { case timeout, memory, crashed }

    public struct Output: Sendable {
        public var status: Int32
        public var stop: Stop?
        public var stdout: String
        public var stderr: String
        public var seconds: Double
    }

    public enum Failure: LocalizedError {
        case cannotStart(String)
        public var errorDescription: String? { if case .cannotStart(let m) = self { return "The program couldn't be started: \(m)" }; return nil }
    }

    /// What one program may do, on top of the fixed rules.
    public struct Rules: Sendable {
        /// Folders in places that are otherwise closed (your home folder, other disks, temporary folders).
        public var readable: [URL] = []
        public var writable: [URL] = []
        /// Compilers start other programs. The code you write may not.
        public var mayStartPrograms = false
        public init(readable: [URL] = [], writable: [URL] = [], mayStartPrograms: Bool = false) {
            self.readable = readable
            self.writable = writable
            self.mayStartPrograms = mayStartPrograms
        }

        var profile: String {
            let path = { (u: URL) in "(subpath \"" + Sandbox.realPath(u).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\")" }
            let write = writable.map(path).joined(separator: " "), read = (readable + writable).map(path).joined(separator: " ")
            return """
            (version 1)
            (allow default)
            (deny network*)
            (deny mach-lookup)
            (deny appleevent-send)
            (deny signal)
            (allow signal (target self))
            (deny file-write*)
            (allow file-write* (literal "/dev/null") \(write))
            (deny file-read* (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders") (subpath "/Library/Keychains"))
            (allow file-read-metadata)
            (allow file-read* \(read))
            \(mayStartPrograms ? "(allow signal (target children))" : "(deny process-fork)")
            """
        }
    }

    /// The path with symlinks resolved, the way the sandbox sees it (/tmp is /private/tmp).
    static func realPath(_ url: URL) -> String {
        guard let p = realpath(url.path, nil) else { return url.path }
        defer { free(p) }
        return String(cString: p)
    }

    /// Longer output is cut; the program keeps running so that it isn't blocked on a full pipe.
    static let maxOutput = 20_000

    public static func run(_ program: URL, _ arguments: [String], in folder: URL, environment: [String: String], rules: Rules,
                           seconds limit: Double, megabytes: Int) throws -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", rules.profile, program.path] + arguments
        p.currentDirectoryURL = folder
        p.environment = environment // only this: no API keys or anything else from HoverRead's own
        p.standardInput = FileHandle.nullDevice
        let out = Collector(), err = Collector()
        p.standardOutput = out.pipe
        p.standardError = err.pipe
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        let start = Date()
        do { try p.run() } catch { throw Failure.cannotStart(error.localizedDescription) }

        var stop: Stop?
        while done.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
            if Date().timeIntervalSince(start) > limit { stop = .timeout } else if footprint(p.processIdentifier) > megabytes << 20 { stop = .memory }
            if stop != nil {
                kill(p.processIdentifier, SIGKILL)
                done.wait()
                break
            }
        }
        let seconds = Date().timeIntervalSince(start)
        if stop == nil, p.terminationReason == .uncaughtSignal { stop = .crashed }
        return Output(status: p.terminationStatus, stop: stop, stdout: out.finish(), stderr: err.finish(), seconds: seconds)
    }

    /// Memory in use, as Activity Monitor counts it.
    private static func footprint(_ pid: pid_t) -> Int {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Int(clamping: info.ri_phys_footprint) : 0
    }

    /// Reads a pipe to its end on the side, keeping the first `maxOutput` bytes.
    private final class Collector: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private var data = Data()
        private var cut = false
        private let ended = DispatchSemaphore(value: 0)

        init() {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let chunk = h.availableData
                guard let self else { return }
                if chunk.isEmpty { h.readabilityHandler = nil; self.ended.signal(); return }
                self.lock.lock()
                let room = Sandbox.maxOutput - self.data.count
                if chunk.count > room { self.cut = true }
                if room > 0 { self.data.append(chunk.prefix(room)) }
                self.lock.unlock()
            }
        }

        func finish() -> String {
            // A child left behind could hold the pipe open: don't wait for it long.
            _ = ended.wait(timeout: .now() + 0.5)
            pipe.fileHandleForReading.readabilityHandler = nil
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self) + (cut ? "\n[… output cut here]" : "")
        }
    }
}
