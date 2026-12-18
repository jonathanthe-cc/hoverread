import Foundation
import Security
import HoverReadCore

enum GeminiError: LocalizedError {
    case noKey
    case http(Int, String)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "No Gemini API key. Add one to the Keychain as GEMINI_API_KEY."
        case let .http(code, message): return "Gemini answered \(code): \(message)"
        case .unreadable: return "Gemini's answer couldn't be read."
        }
    }
}

/// Calls Gemini's `generateContent`. The key comes from the GEMINI_API_KEY environment variable or
/// the Keychain item of that name, is sent only in the `x-goog-api-key` header, and is never logged.
enum GeminiClient {
    static var model: String { UserDefaults.standard.string(forKey: "geminiModel") ?? GeminiReview.defaultModel }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedKey: String?

    /// Reads the key once per launch (the Keychain may ask to allow HoverRead the first time).
    static func apiKey() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cachedKey { return cachedKey }
        if let env = ProcessInfo.processInfo.environment["GEMINI_API_KEY"], !env.isEmpty {
            cachedKey = env
            return env
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "GEMINI_API_KEY",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty
        else { return nil }
        cachedKey = key
        return key
    }

    /// Where the key came from, for Settings: the environment wins over the Keychain.
    static var keyFromEnvironment: Bool {
        !(ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").isEmpty
    }

    /// Stores the key in the Keychain item `GEMINI_API_KEY` (replacing any there). Nil or empty removes it.
    @discardableResult
    static func saveKey(_ key: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "GEMINI_API_KEY"]
        SecItemDelete(match as CFDictionary)
        cachedKey = nil
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return true }
        var add = match
        add[kSecAttrAccount as String] = NSUserName()
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrLabel as String] = "GEMINI_API_KEY (HoverRead)"
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        cachedKey = key
        return true
    }

    /// Streams the answer for `body` (a `GeminiAsk.request`), yielding text as it arrives.
    /// Throws `GeminiError` for HTTP and stream errors, `URLError` when offline.
    static func stream(_ body: Data) -> AsyncThrowingStream<GeminiAsk.StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let key = apiKey() else { throw GeminiError.noKey }
                    var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse")!)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 60
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
                    request.httpBody = body
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw GeminiError.unreadable }
                    guard http.statusCode == 200 else {
                        var data = Data()
                        for try await b in bytes { data.append(b); if data.count > 64_000 { break } }
                        let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                        throw GeminiError.http(http.statusCode, message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
                    }
                    for try await line in bytes.lines {
                        for event in GeminiAsk.parse(sseLine: line) ?? [] {
                            if case .error(let message) = event { throw GeminiError.http(http.statusCode, message) }
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Retries twice when Gemini is busy (429/503), waiting 2 s and then 6 s.
    /// `model` and `timeout` are for longer jobs on a stronger model (practice exercises).
    static func generate(_ body: Data, model: String = GeminiClient.model, timeout: TimeInterval = 60) async throws -> Data {
        var attempt = 0
        while true {
            do {
                return try await generateOnce(body, model: model, timeout: timeout)
            } catch GeminiError.http(let code, _) where (code == 429 || code == 503) && attempt < 2 {
                attempt += 1
                try await Task.sleep(for: .seconds(attempt == 1 ? 2 : 6))
            }
        }
    }

    private static func generateOnce(_ body: Data, model: String, timeout: TimeInterval) async throws -> Data {
        guard let key = apiKey() else { throw GeminiError.noKey }
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GeminiError.unreadable }
        guard http.statusCode == 200 else {
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
            throw GeminiError.http(http.statusCode, message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }

    /// The models this key can use for `generateContent`, by ID.
    static func models() async throws -> [String] {
        guard let key = apiKey() else { throw GeminiError.noKey }
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GeminiError.unreadable }
        guard http.statusCode == 200 else { throw GeminiError.http(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode)) }
        let all = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["models"] as? [[String: Any]] ?? []
        return all.filter { ($0["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true }
            .compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
    }
}
