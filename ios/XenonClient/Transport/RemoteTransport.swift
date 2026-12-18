import Foundation
import ImageIO
import Network
import OSLog
import UniformTypeIdentifiers

internal enum TransportEvent: Sendable {
    case state(ConnectionState)
    case server(WireServerEvent)
}

internal actor RemoteTransport {
    private static let maxUploadBytes = 25 * 1024 * 1024
    private static let maxTextChunkUTF8 = 16 * 1024
    private static let unauthorizedCloseCode = 4401
    private static let log = Logger(subsystem: "io.nimbusdev.xenon", category: "transport")

    private let session: URLSession
    private let wsSession: URLSession
    private var socketTask: URLSessionWebSocketTask?
    private var loopTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var lastPongAt: Date = Date()

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)

        let wsConfig = URLSessionConfiguration.default
        wsConfig.waitsForConnectivity = false
        self.wsSession = URLSession(configuration: wsConfig)
    }

    func pair(target: PairingTarget, deviceLabel: String) async throws(RemoteError) -> (token: String, hostName: String) {
        var req = URLRequest(url: target.endpoint.url(path: "/pair"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(WirePairRequest(code: target.code, label: deviceLabel))
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200..<300:
            guard let decoded = try? JSONDecoder().decode(WirePairResponse.self, from: data) else {
                throw .server("Invalid pairing response.")
            }
            return (decoded.token, decoded.hostName)
        case 401: throw .pairingRejected
        case 429: throw .rateLimited
        default: throw .server(Self.errorMessage(from: data, fallback: "Pairing failed (\(http.statusCode))."))
        }
    }

    func fetchWorkspaces(endpoint: HostEndpoint, token: String) async throws(RemoteError) -> [Workspace] {
        let data = try await authedRequest(method: "GET", url: endpoint.url(path: "/api/workspaces"), token: token)
        guard let wire = try? JSONDecoder().decode([WireWorkspace].self, from: data) else {
            throw .server("Invalid workspace list.")
        }
        return wire.map { $0.toDomain() }
    }

    func fetchTerminals(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID) async throws(RemoteError) -> [TerminalTab] {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let data = try await authedRequest(method: "GET", url: endpoint.url(path: "/api/workspaces/\(encoded)/terminals"), token: token)
        guard let wire = try? JSONDecoder().decode([WireTerminal].self, from: data) else {
            throw .server("Invalid terminal list.")
        }
        return wire.map { $0.toDomain() }
    }

    func createTerminal(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID) async throws(RemoteError) -> TerminalTab {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let data = try await authedRequest(method: "POST", url: endpoint.url(path: "/api/workspaces/\(encoded)/terminals"), token: token)
        guard let wire = try? JSONDecoder().decode(WireTerminal.self, from: data) else {
            throw .server("Could not create terminal.")
        }
        return wire.toDomain()
    }

    func closeTerminal(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID, tabID: TabID) async throws(RemoteError) {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        _ = try await authedRequest(
            method: "DELETE",
            url: endpoint.url(path: "/api/workspaces/\(encoded)/terminals/\(tabID.rawValue)"),
            token: token
        )
    }

    func closeWorkspace(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID) async throws(RemoteError) {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        _ = try await authedRequest(method: "DELETE", url: endpoint.url(path: "/api/workspaces/\(encoded)"), token: token)
    }

    func fetchTasks(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID) async throws(RemoteError) -> [WorkspaceTask] {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let data = try await authedRequest(method: "GET", url: endpoint.url(path: "/api/workspaces/\(encoded)/tasks"), token: token)
        guard let wire = try? JSONDecoder().decode([WireTask].self, from: data) else {
            throw .server("Invalid task list.")
        }
        return wire.map { $0.toDomain() }
    }

    func fetchWorklist(endpoint: HostEndpoint, token: String, workspaceID: WorkspaceID) async throws(RemoteError) -> Worklist {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let data = try await authedRequest(method: "GET", url: endpoint.url(path: "/api/workspaces/\(encoded)/worklist"), token: token)
        guard let wire = try? JSONDecoder().decode(WireWorklist.self, from: data) else {
            throw .server("Invalid worklist.")
        }
        return wire.toDomain()
    }

    func fetchFiles(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        directory: String,
        includeHidden: Bool
    ) async throws(RemoteError) -> FileListing {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        var items: [URLQueryItem] = []
        if !directory.isEmpty { items.append(URLQueryItem(name: "dir", value: directory)) }
        if includeHidden { items.append(URLQueryItem(name: "hidden", value: "1")) }
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/files", queryItems: items)
        let data = try await authedRequest(method: "GET", url: url, token: token)
        guard let wire = try? JSONDecoder().decode(WireFileList.self, from: data) else {
            throw .server("Invalid file listing.")
        }
        return wire.toDomain()
    }

    func searchFiles(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        query: String,
        includeHidden: Bool
    ) async throws(RemoteError) -> [FileEntry] {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        var items = [URLQueryItem(name: "q", value: query)]
        if includeHidden { items.append(URLQueryItem(name: "hidden", value: "1")) }
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/files", queryItems: items)
        let data = try await authedRequest(method: "GET", url: url, token: token)
        guard let wire = try? JSONDecoder().decode(WireFileList.self, from: data) else {
            throw .server("Invalid search results.")
        }
        return wire.toDomain().entries
    }

    func readFile(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> WorkspaceFile {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(
            path: "/api/workspaces/\(encoded)/file",
            queryItems: [URLQueryItem(name: "path", value: path)]
        )
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200..<300:
            guard let wire = try? JSONDecoder().decode(WireFileDocument.self, from: data) else {
                throw .server("Invalid file response.")
            }
            return wire.toDomain(workspaceID: workspaceID)
        case 401: throw .unauthorized
        case 415: throw .binaryFile
        default: throw .server(Self.errorMessage(from: data, fallback: "Could not read file (\(http.statusCode))."))
        }
    }

    func fetchAI(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID
    ) async throws(RemoteError) -> AIInventory {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/ai")
        let data = try await authedRequest(method: "GET", url: url, token: token)
        guard let wire = try? JSONDecoder().decode(WireAIInventory.self, from: data) else {
            throw .server("Invalid AI inventory response.")
        }
        return wire.toDomain()
    }

    func fetchRawFile(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> RawHostFile {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(
            path: "/api/workspaces/\(encoded)/file",
            queryItems: [
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "raw", value: "1"),
            ]
        )
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200:
            let rawType = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            let parts = rawType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            let mime = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
            let charset = parts.dropFirst().compactMap { part -> String? in
                let lower = part.lowercased()
                guard lower.hasPrefix("charset=") else { return nil }
                return String(part.dropFirst("charset=".count))
            }.first
            return RawHostFile(data: data, mimeType: mime, textEncodingName: charset)
        case 401:
            throw .unauthorized
        default:
            throw .server(Self.errorMessage(from: data, fallback: "Could not read file (\(http.statusCode))."))
        }
    }

    func fetchWorkspaceIcon(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID
    ) async throws(RemoteError) -> RawHostFile? {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/icon")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200:
            let rawType = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            let mime = rawType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) }
                ?? "application/octet-stream"
            return RawHostFile(data: data, mimeType: mime, textEncodingName: nil)
        case 404:
            return nil
        case 401:
            throw .unauthorized
        default:
            throw .server(Self.errorMessage(from: data, fallback: "Could not read workspace icon (\(http.statusCode))."))
        }
    }

    func downloadRawFile(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        path: String
    ) async throws(RemoteError) -> URL {
        let raw = try await fetchRawFile(endpoint: endpoint, token: token, workspaceID: workspaceID, path: path)
        let name = (path as NSString).lastPathComponent
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xenon-preview", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(name.isEmpty ? "file" : name)
            try raw.data.write(to: dest, options: .atomic)
            return dest
        } catch {
            throw .server("Could not cache preview file.")
        }
    }

    func writeFile(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        path: String,
        content: String,
        mode: InternalWriteMode
    ) async throws(RemoteError) -> InternalWriteResult {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/file")
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(
            WireWriteFileRequest(path: path, content: content, precondition: WireWritePrecondition(mode))
        )
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200..<300:
            guard let wire = try? JSONDecoder().decode(WireWriteFileResponse.self, from: data) else {
                throw .server("Invalid save response.")
            }
            let modified = wire.modifiedMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            return .saved(revision: FileRevision(wire.sha256), byteCount: wire.bytes, modifiedAt: modified)
        case 401:
            throw .unauthorized
        case 409:
            guard let wire = try? JSONDecoder().decode(WireFileConflict.self, from: data) else {
                throw .server("File changed on disk.")
            }
            return .conflict(wire.toDomain(workspaceID: workspaceID))
        default:
            throw .server(Self.errorMessage(from: data, fallback: "Save failed (\(http.statusCode))."))
        }
    }

    func performFileOp(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        operation: FileOperation
    ) async throws(RemoteError) {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let url = endpoint.url(path: "/api/workspaces/\(encoded)/files/op")
        let body = try? JSONEncoder().encode(WireFileOpRequest(operation))
        _ = try await authedRequest(
            method: "POST",
            url: url,
            token: token,
            body: body,
            contentType: "application/json"
        )
    }

    func editWorklist(
        endpoint: HostEndpoint,
        token: String,
        workspaceID: WorkspaceID,
        action: WorklistAction
    ) async throws(RemoteError) -> Worklist {
        let encoded = Self.encodeSegment(workspaceID.rawValue)
        let body = try? JSONEncoder().encode(WireWorklistEdit(action))
        let data = try await authedRequest(
            method: "POST",
            url: endpoint.url(path: "/api/workspaces/\(encoded)/worklist"),
            token: token,
            body: body,
            contentType: "application/json"
        )
        guard let wire = try? JSONDecoder().decode(WireWorklist.self, from: data) else {
            throw .server("Invalid worklist response.")
        }
        return wire.toDomain()
    }

    func uploadImage(endpoint: HostEndpoint, token: String, rawData: Data) async throws(RemoteError) -> String {
        let (bytes, mime) = try Self.normalizeImage(rawData)
        guard bytes.count <= Self.maxUploadBytes else {
            throw .invalidImage("Image exceeds the 25 MB limit.")
        }
        let data = try await authedRequest(
            method: "POST",
            url: endpoint.url(path: "/api/uploads"),
            token: token,
            body: bytes,
            contentType: mime
        )
        guard let decoded = try? JSONDecoder().decode(WireUploadResponse.self, from: data) else {
            throw .server("Invalid upload response.")
        }
        return decoded.path
    }

    func connect(endpoint: HostEndpoint, token: String, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        disconnect()
        startPathMonitor()
        loopTask = Task { [weak self] in
            await self?.runSocketLoop(endpoint: endpoint, token: token, onEvent: onEvent)
        }
    }

    func disconnect() {
        loopTask?.cancel()
        loopTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        socketTask?.cancel(with: .normalClosure, reason: nil)
        socketTask = nil
    }

    func send(_ msg: WireClientMsg) async {
        if case .text(let str) = msg, str.utf8.count > Self.maxTextChunkUTF8 {
            for chunk in Self.chunkUTF8(str, maxBytes: Self.maxTextChunkUTF8) {
                await sendSingle(.text(chunk))
            }
            return
        }
        await sendSingle(msg)
    }

    private func sendSingle(_ msg: WireClientMsg) async {
        guard let socketTask,
              let data = try? JSONEncoder().encode(msg),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        try? await socketTask.send(.string(text))
    }

    private enum ReceiveOutcome {
        case revoked
        case dropped(readyAt: Date?)
    }

    private func runSocketLoop(
        endpoint: HostEndpoint,
        token: String,
        onEvent: @escaping @Sendable (TransportEvent) -> Void
    ) async {
        var attempt = 0
        while !Task.isCancelled {
            onEvent(.state(attempt == 0 ? .connecting : .reconnecting(attempt: attempt)))
            let task = wsSession.webSocketTask(with: endpoint.webSocketURL())
            socketTask = task
            lastPongAt = Date()
            task.resume()
            await sendSingle(.hello(token: token))

            let pinger = Task { [weak self] in
                await self?.pingLoop(task: task)
            }
            let outcome = await receiveLoop(task: task, onEvent: onEvent)
            pinger.cancel()
            task.cancel(with: .goingAway, reason: nil)
            if socketTask === task { socketTask = nil }

            switch outcome {
            case .revoked:
                onEvent(.state(.revoked))
                return
            case .dropped(let readyAt):
                if let readyAt, Date().timeIntervalSince(readyAt) >= 10 {
                    attempt = 0
                }
            }
            if Task.isCancelled {
                onEvent(.state(.disconnected))
                return
            }
            attempt += 1
            let delayMs = min(5_000, 500 * (1 << min(attempt - 1, 4)))
            onEvent(.state(.reconnecting(attempt: attempt)))
            try? await Task.sleep(for: .milliseconds(delayMs))
        }
    }

    private func receiveLoop(
        task: URLSessionWebSocketTask,
        onEvent: @escaping @Sendable (TransportEvent) -> Void
    ) async -> ReceiveOutcome {
        let decoder = JSONDecoder()
        var readyAt: Date?
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                lastPongAt = Date()
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let raw): data = raw
                @unknown default: continue
                }
                guard let envelope = try? decoder.decode(WireServerEnvelope.self, from: data) else {
                    continue
                }
                if case .ready(_, _, let build) = envelope.event {
                    readyAt = Date()
                    onEvent(.state(.connected(serverBuild: build)))
                }
                if case .closed(.revoked) = envelope.event {
                    onEvent(.server(envelope.event))
                    return .revoked
                }
                onEvent(.server(envelope.event))
            } catch {
                let code = task.closeCode.rawValue
                Self.log.notice("ws receive ended (code=\(code, privacy: .public), wasReady=\(readyAt != nil, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                if code == Self.unauthorizedCloseCode {
                    return .revoked
                }
                return .dropped(readyAt: readyAt)
            }
        }
        return .dropped(readyAt: readyAt)
    }

    private func pingLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            await sendSingle(.ping)
            try? await Task.sleep(for: .seconds(5))
            if Date().timeIntervalSince(lastPongAt) >= 20 {
                Self.log.notice("ws ping timeout (>=20s since last inbound frame); closing socket")
                task.cancel(with: .abnormalClosure, reason: nil)
                return
            }
        }
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { await self?.nudgeSocketOnPathChange() }
        }
        monitor.start(queue: DispatchQueue(label: "io.nimbusdev.xenon.net"))
        pathMonitor = monitor
    }

    private func nudgeSocketOnPathChange() {
        guard let task = socketTask else { return }
        let probeAt = Date()
        Task {
            if let data = try? JSONEncoder().encode(WireClientMsg.ping),
               let text = String(data: data, encoding: .utf8)
            {
                try? await task.send(.string(text))
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            await self?.cancelIfUnanswered(task: task, since: probeAt)
        }
    }

    private func cancelIfUnanswered(task: URLSessionWebSocketTask, since probeAt: Date) {
        guard socketTask === task, lastPongAt < probeAt else { return }
        Self.log.notice("ws path-change ping unanswered after 4s; closing stale socket")
        task.cancel(with: .goingAway, reason: nil)
    }

    private func authedRequest(
        method: String,
        url: URL,
        token: String,
        body: Data? = nil,
        contentType: String? = nil
    ) async throws(RemoteError) -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req.httpBody = body
        let (data, http) = try await perform(req)
        switch http.statusCode {
        case 200..<300: return data
        case 401: throw .unauthorized
        default: throw .server(Self.errorMessage(from: data, fallback: "Request failed (\(http.statusCode))."))
        }
    }

    private func perform(_ req: URLRequest) async throws(RemoteError) -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw RemoteError.network("Unexpected response.")
            }
            return (data, http)
        } catch let err as RemoteError {
            throw err
        } catch {
            throw .network(error.localizedDescription)
        }
    }

    private static func errorMessage(from data: Data, fallback: String) -> String {
        if let decoded = try? JSONDecoder().decode(WireErrorResponse.self, from: data),
           let msg = decoded.error ?? decoded.msg, !msg.isEmpty
        {
            return msg
        }
        return fallback
    }

    private static func encodeSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? raw
    }

    private static func chunkUTF8(_ text: String, maxBytes: Int) -> [String] {
        var result: [String] = []
        var current = ""
        var currentBytes = 0
        for ch in text {
            let len = ch.utf8.count
            if currentBytes + len > maxBytes && !current.isEmpty {
                result.append(current)
                current = ""
                currentBytes = 0
            }
            current.append(ch)
            currentBytes += len
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Transcodes HEIC/RAW photos to JPEG so Linux coding agents can read them cleanly;
    /// preserves PNG, JPEG, GIF, and WebP bytes directly.
    private static func normalizeImage(_ data: Data) throws(RemoteError) -> (Data, String) {
        guard !data.isEmpty else { throw .invalidImage("Empty image.") }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let typeID = CGImageSourceGetType(src) as String?
        else {
            throw .invalidImage("Unsupported image format.")
        }
        switch typeID {
        case UTType.png.identifier: return (data, "image/png")
        case UTType.jpeg.identifier: return (data, "image/jpeg")
        case UTType.gif.identifier: return (data, "image/gif")
        case UTType.webP.identifier: return (data, "image/webp")
        default:
            guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw .invalidImage("Could not decode image.")
            }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw .invalidImage("Could not encode JPEG.")
            }
            CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw .invalidImage("Could not finalize JPEG.")
            }
            return (out as Data, "image/jpeg")
        }
    }
}
