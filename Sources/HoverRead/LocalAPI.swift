import Foundation
import Network
import HoverReadCore

/// A local HTTP API for Shortcuts, Raycast, scripts and the like, on 127.0.0.1 only and off until
/// you turn it on. Every request needs the token (menu → Local API → Copy token).
///
///     GET  /v1/status              speaking, lesson and due counts
///     POST /v1/speak               {"text": "..."} reads it aloud
///     POST /v1/stop
///     POST /v1/read-article        reads the article in the front browser window (like ⌃⌥W)
///     GET  /v1/lessons             your lessons
///     POST /v1/lessons             {"url": "..."} or {"text": "...", "title": "...", "url": "..."}
///     POST /v1/practice            {"text": "...", "title": "...", "url": "..."} makes a practice exercise in the background
@MainActor
final class LocalAPI {
    static let port: UInt16 = 47_823

    typealias Handler = @MainActor (LocalHTTP.Request) async -> (Int, Any)

    private var listener: NWListener?
    private let handler: Handler
    private let defaults = UserDefaults.standard

    init(handler: @escaping Handler) { self.handler = handler }

    var isOn: Bool { listener != nil }

    var enabled: Bool {
        get { defaults.bool(forKey: "localAPI") }
        set { defaults.set(newValue, forKey: "localAPI"); newValue ? start() : stop() }
    }

    /// A random token, made the first time it's needed.
    var token: String {
        if let t = defaults.string(forKey: "localAPIToken"), t.count >= 32 { return t }
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        defaults.set(t, forKey: "localAPIToken")
        return t
    }

    func newToken() {
        defaults.removeObject(forKey: "localAPIToken")
        _ = token
    }

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in
                Task { @MainActor in self?.serve(c) }
            }
            l.stateUpdateHandler = { state in
                if case .failed(let error) = state { NSLog("HoverRead: local API stopped: \(error)") }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            NSLog("HoverRead: local API couldn't start: \(error)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .main)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { c.cancel(); return }
                let all = buffer + (data ?? Data())
                switch LocalHTTP.parse(all) {
                case .needMore where !done && error == nil:
                    self.receive(c, buffer: all)
                case .complete(let request):
                    Task { @MainActor in
                        let (status, body): (Int, Any)
                        if let refusal = LocalHTTP.refusal(request, token: self.token, port: Self.port) {
                            (status, body) = (refusal.status, ["error": refusal.message])
                        } else {
                            (status, body) = await self.handler(request)
                        }
                        c.send(content: LocalHTTP.response(status, body), completion: .contentProcessed { _ in c.cancel() })
                    }
                default:
                    c.send(content: LocalHTTP.response(400, ["error": "Bad request"]), completion: .contentProcessed { _ in c.cancel() })
                }
            }
        }
    }
}
