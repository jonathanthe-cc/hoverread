import Foundation
import HoverReadCore

/// Where the TTS runtime and model live.
enum ModelLocator {
    static let modelName = "phonon-40m-multilingual"

    static var installedModelURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HoverRead/models/\(modelName)", isDirectory: true)
    }

    /// `HOVERREAD_MODEL_DIR`, else Application Support. Must contain config.json and the q8 weights.
    static func modelDirectory() -> URL? {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["HOVERREAD_MODEL_DIR"] {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        candidates.append(installedModelURL)
        return candidates.first { dir in
            let d = dir.resolvingSymlinksInPath()
            return FileManager.default.fileExists(atPath: d.appendingPathComponent("config.json").path)
                && FileManager.default.fileExists(atPath: d.appendingPathComponent("model.q8.gguf").path)
        }?.resolvingSymlinksInPath()
    }

    /// The `ptts` runtime bundled in Contents/MacOS, or `HOVERREAD_PTTS` for development.
    static func runtime() -> URL? {
        if let env = ProcessInfo.processInfo.environment["HOVERREAD_PTTS"],
           FileManager.default.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        return Bundle.main.url(forAuxiliaryExecutable: "ptts")
    }
}

/// Phonon 40m multilingual through the bundled `ptts` runtime (Rust, CPU, q8 weights).
/// Each call synthesizes one sentence: about 0.3 s on an M2, model load included.
/// Runs fully offline: HF_HUB_OFFLINE=1 and a local model folder.
final class PhononEngine {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Options {
        var voiceID: String?            // catalog voice ID; nil = the model's built-in voice
        var temperature: Double = 0.3
        var seed: UInt64?               // nil = the runtime's fixed default seed
        var durationDelta: Double = 0
    }

    let runtime: URL
    let model: URL
    let voiceCatalog: URL?

    init(runtime: URL, model: URL, voiceCatalog: URL?) {
        self.runtime = runtime
        self.model = model
        self.voiceCatalog = voiceCatalog
    }

    var displayName: String { "Phonon 40m multilingual (on device)" }

    func synthesize(_ text: String, language: String, options: Options = Options()) async throws -> PCMAudio {
        let process = Process()
        process.executableURL = runtime
        var args = ["--model", model.path, "--lang", language, "--quant", "q8", "-o", "/dev/stdout",
                    "--temperature", String(format: "%.2f", options.temperature)]
        if let id = options.voiceID, !id.isEmpty, let catalog = voiceCatalog {
            args += ["--voice-catalog", catalog.path, "--voice", id]
        }
        if let seed = options.seed { args += ["--seed", String(seed)] }
        if options.durationDelta != 0 { args += ["--condition", String(format: "duration_delta=%.2f", options.durationDelta)] }
        args += ["--", text] // "--" so text starting with "-" isn't read as an option
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "1"
        process.environment = env
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PCMAudio, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try process.run() } catch { cont.resume(throwing: error); return }
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, let audio = WAV.decode(data) else {
                        cont.resume(throwing: Failure(description: "ptts exited with \(process.terminationStatus)"))
                        return
                    }
                    cont.resume(returning: audio)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
