import Foundation
import Network
import FoundationModels

/// The browser extension talks to SlydeBack through this tiny HTTP server on 127.0.0.1.
/// It is how the extension reaches Apple Intelligence and the user's cards: a sandboxed
/// Mac App Store app can listen on localhost, but can't register Chrome's native-messaging host.
///
/// Only loopback connections are accepted, and any request carrying a web page's Origin is
/// refused, so websites can't use it. (Chrome sends chrome-extension://… or no Origin at all
/// for the extension's own requests.)
///
///   GET  /v1/status  → {"ok", "available", "cards": [{id, name, kind}], "cardID", "level"}
///   POST /v1/reply   {post, draft, cardID?, level?, shorten?} → NDJSON lines:
///        {"type":"takes","takes":[…]} (the user's takes it's using), {"type":"partial","text":…} …
///        then {"type":"done","text":…} or {"type":"error","message":…}
///   POST /v1/takes   {text, post} → {"ok", "saved"}: a reply the user just posted on X
@MainActor
final class LocalBridge {
    static let shared = LocalBridge()
    static let port: UInt16 = 47853

    private var listener: NWListener?
    /// One reply at a time: the on-device model runs one request anyway, and a new request
    /// (the user kept typing) makes the old one useless.
    private var current: (task: Task<Void, Never>, connection: NWConnection)?

    private(set) var problem: String?

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredInterfaceType = .loopback
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    if case .failed(let error) = state { self?.problem = "Browser connection failed: \(error)" }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            problem = "Browser connection failed: \(error.localizedDescription)"
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if buffer.count > 256 * 1024 { connection.cancel(); return }
                if let request = HTTPRequest(buffer) {
                    self.handle(request, on: connection)
                } else if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func handle(_ request: HTTPRequest, on connection: NWConnection) {
        // A web page's requests always carry its own Origin (https://…), which it can't fake, so
        // those are refused. The extension's carry chrome-extension://, or none at all.
        guard request.origin.isEmpty || request.origin.hasPrefix("chrome-extension://") else {
            send(status: "403 Forbidden", json: ["ok": false, "message": "Only the SlydeBack extension can use this."], on: connection)
            return
        }
        switch (request.method, request.path) {
        case ("GET", "/v1/status"):
            send(status: "200 OK", json: statusJSON(), on: connection)
        case ("POST", "/v1/reply"):
            startReply(request.json, on: connection)
        case ("POST", "/v1/takes"):
            let saved = TakeStore.shared.addPosted((request.json["text"] as? String) ?? "",
                                                   post: (request.json["post"] as? String) ?? "")
            send(status: "200 OK", json: ["ok": true, "saved": saved], on: connection)
        case ("OPTIONS", _):
            send(status: "204 No Content", json: nil, on: connection)
        default:
            send(status: "404 Not Found", json: ["ok": false], on: connection)
        }
    }

    private var warmedAt = Date.distantPast

    /// The extension asks for status when you click into a reply box, so that's when the model
    /// is loaded: a cold model took over a minute before its first word.
    private func prewarm() {
        guard Enhancer.availabilityProblem == nil, Date().timeIntervalSince(warmedAt) > 120 else { return }
        warmedAt = Date()
        let kind = CardStore.shared.selected?.promotionKind ?? .me
        LanguageModelSession(instructions: ReplyPrompt.instructions(for: kind)).prewarm()
    }

    private func statusJSON() -> [String: Any] {
        prewarm()
        let store = CardStore.shared
        return [
            "ok": true,
            "available": Enhancer.availabilityProblem == nil,
            "problem": Enhancer.availabilityProblem ?? "",
            "cards": store.cards.map { ["id": $0.id.uuidString, "name": $0.name, "kind": $0.promotionKind.rawValue] },
            "cardID": store.selected?.id.uuidString ?? "",
            "level": store.level.rawValue,
            "takes": TakeStore.shared.takes.count,
            "saveReplies": TakeStore.shared.savePostedReplies,
        ]
    }

    // MARK: Replies

    private func startReply(_ body: [String: Any], on connection: NWConnection) {
        current?.task.cancel()
        current?.connection.cancel()

        let store = CardStore.shared
        let cardID = (body["cardID"] as? String).flatMap(UUID.init(uuidString:))
        guard let topic = store.cards.first(where: { $0.id == cardID }) ?? store.selected else {
            send(status: "200 OK", json: ["type": "error", "message": "Add a card in SlydeBack first."], on: connection)
            return
        }
        let level = (body["level"] as? String).flatMap(PitchLevel.init(rawValue:)) ?? store.level
        let post = String(((body["post"] as? String) ?? "").prefix(Enhancer.conversationLimit))
        let draft = String(((body["draft"] as? String) ?? "").prefix(ReplyPrompt.roughMessageLimit))
        let shorten = (body["shorten"] as? String) ?? ""
        let voice = store.voice
        let allTakes = TakeStore.shared.takes

        connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8),
                        completion: .contentProcessed { _ in })
        let writer = LineWriter(connection: connection)
        let task = Task.detached {
            do {
                if let problem = Enhancer.availabilityProblem { throw Enhancer.Failure.unavailable(problem) }
                let text: String
                if !shorten.isEmpty {
                    let out = try await LanguageModelSession().respond(to: ReplyPrompt.shortenPrompt(shorten, kind: .reply),
                                                                      options: GenerationOptions(maximumResponseTokens: DraftKind.reply.maxResponseTokens)).content
                    text = ReplyPrompt.clean(out, kind: .reply)
                } else {
                    // The user's own material for a short draft, picked on this Mac.
                    let matched = TakeMatcher.best(for: post, draft: draft, in: allTakes)
                    let ids = Set(matched.map(\.id))
                    let examples = allTakes.lazy.filter { $0.source == .posted && !ids.contains($0.id) }
                        .prefix(ReplyPrompt.examplesLimit).map { String($0.text.prefix(ReplyPrompt.takeCharacterLimit)) }
                    await writer.send(["type": "takes", "takes": matched.map(\.text)])
                    let session = LanguageModelSession(instructions: ReplyPrompt.instructions(for: topic.promotionKind))
                    text = try await ReplyWriter.stream(
                        session: session,
                        conversation: post.isEmpty ? "(no post given)" : post,
                        roughMessage: draft, topic: topic, level: level, kind: .reply, voice: voice,
                        takes: matched.map(\.text), examples: Array(examples)
                    ) { partial in
                        await writer.send(["type": "partial", "text": partial])
                    }
                }
                try Task.checkCancellation()
                await writer.send(["type": "done", "text": text])
            } catch is CancellationError {
            } catch {
                await writer.send(["type": "error", "message": error.localizedDescription])
            }
            await writer.close()
        }
        current = (task, connection)
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: task.cancel()
            default: break
            }
        }
    }

    private func send(status: String, json: [String: Any]?, on connection: NWConnection) {
        var body = Data()
        if let json, let data = try? JSONSerialization.data(withJSONObject: json) { body = data }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Sends one JSON object per line, in order, on a streaming response.
private actor LineWriter {
    let connection: NWConnection
    private var lastPartial = ""

    init(connection: NWConnection) { self.connection = connection }

    func send(_ object: [String: Any]) async {
        if object["type"] as? String == "partial" {
            let text = object["text"] as? String ?? ""
            guard text != lastPartial else { return }
            lastPartial = text
        }
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in done.resume() })
        }
    }

    func close() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }
}

/// Just enough HTTP/1.1 parsing for the extension's requests. Nil until the whole request arrived.
private struct HTTPRequest {
    let method: String
    let path: String
    let origin: String
    let json: [String: Any]

    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        method = String(first[0])
        path = String(first[1].split(separator: "?").first ?? "")
        origin = headers["origin"] ?? ""
        json = (try? JSONSerialization.jsonObject(with: Data(body.prefix(length)))) as? [String: Any] ?? [:]
    }
}
