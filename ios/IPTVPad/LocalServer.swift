import Foundation
import Network

struct Request {
    let method: String
    let target: String
    let headers: [String: String]
    var body: Data
}

/// Server HTTP minimo su localhost (solo connessioni dal dispositivo stesso).
/// - `/…`: l'interfaccia, dalla cartella `www` del bundle
/// - `/__p/<http|https>/<host[:porta]>/<percorso>`: proxy verso il provider, come il guscio Fire TV,
///   così l'app non incontra CORS né blocchi HTTP. I webhook di Home Assistant sono bloccati: il backup
///   della configurazione lo scrive solo la LG, l'iPad lo legge e basta.
/// La porta è fissa: localStorage e IndexedDB dell'app sono legati all'indirizzo della pagina.
final class LocalServer: NSObject, URLSessionDataDelegate {
    static let host = "localhost"
    static let port: UInt16 = 47615
    static var baseURL: URL { URL(string: "http://\(host):\(port)/")! }

    static let cors: [(String, String)] = [
        ("Access-Control-Allow-Origin", "*"),
        ("Access-Control-Allow-Headers", "*"),
        ("Access-Control-Allow-Methods", "GET, HEAD, POST, OPTIONS"),
        ("Access-Control-Expose-Headers", "Content-Length, Content-Range, Content-Type, Accept-Ranges"),
    ]

    let root: URL
    let queue = DispatchQueue(label: "org.frengineering.iptvpad.server")
    private var listener: NWListener?
    private var exchanges: [Int: ProxyExchange] = [:]
    private var events: [String] = []
    private var nextId = 0
    private let started = Date()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 7 * 24 * 3600
        config.httpMaximumConnectionsPerHost = 16
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        return URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }()

    init(root: URL) {
        self.root = root
        super.init()
    }

    func start() {
        queue.async { self.listen() }
    }

    private func listen() {
        if let current = listener {
            switch current.state {
            case .ready, .setup, .waiting:
                return
            default:
                current.cancel()
                listener = nil
            }
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            l.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            l.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                if case .failed = state {
                    self.listener?.cancel()
                    self.listener = nil
                    self.queue.asyncAfter(deadline: .now() + 1) { self.listen() }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            NSLog("IPTVPad: server non avviato: %@", String(describing: error))
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.listen() }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard Self.isLoopback(connection.endpoint) else {
            connection.cancel()
            return
        }
        Client(connection: connection, server: self).start()
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address):
            return address.rawValue.first == 127
        case .ipv6(let address):
            if address == IPv6Address.loopback { return true }
            if let v4 = address.asIPv4 { return v4.rawValue.first == 127 }
            return false
        case .name(let name, _):
            return name == "localhost"
        @unknown default:
            return false
        }
    }

    // MARK: - Registro (GET /__log dalla Console: niente credenziali, solo host e ultimo pezzo del percorso)

    func log(_ line: String) {
        let t = String(format: "%8.2f", Date().timeIntervalSince(started))
        events.append("\(t) \(line)")
        if events.count > 300 { events.removeFirst(events.count - 300) }
    }

    func newId() -> Int {
        nextId += 1
        return nextId
    }

    static func label(_ url: URL) -> String {
        let last = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        return "\(url.host ?? "?")/…/\(last)"
    }

    // MARK: - Richieste

    func handle(_ request: Request, _ client: Client) {
        if request.target.hasPrefix("/__log") {
            let text = "proxy attivi: \(exchanges.count)\n" + events.joined(separator: "\n")
            client.respond(status: 200, headers: [("Content-Type", "text/plain; charset=utf-8"), ("Cache-Control", "no-store")],
                           body: Data(text.utf8))
            return
        }
        if request.method == "OPTIONS" {
            client.respond(status: 204, headers: Self.cors, body: Data())
        } else if request.target.hasPrefix("/__p/") {
            proxy(request, client)
        } else {
            serveFile(request, client)
        }
    }

    private func serveFile(_ request: Request, _ client: Client) {
        guard request.method == "GET" || request.method == "HEAD" else {
            client.respond(status: 405, body: Data())
            return
        }
        var path = String(request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "/")
        path = path.removingPercentEncoding ?? path
        if path.hasSuffix("/") { path += "index.html" }
        let relative = String(path.drop(while: { $0 == "/" }))
        guard !relative.split(separator: "/").contains("..") else {
            client.respond(status: 403, body: Data())
            return
        }
        let file = root.appendingPathComponent(relative)
        guard let data = try? Data(contentsOf: file) else {
            client.respond(status: 404, body: Data("not found".utf8))
            return
        }
        client.respond(status: 200,
                       headers: [("Content-Type", Self.mime(file.pathExtension)), ("Cache-Control", "no-cache")],
                       body: data, head: request.method == "HEAD")
    }

    private func proxy(_ request: Request, _ client: Client) {
        let spec = request.target.dropFirst("/__p/".count)
        let parts = spec.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "http" || parts[0] == "https", !parts[1].isEmpty else {
            client.respond(status: 400, headers: Self.cors, body: Data("bad proxy path".utf8))
            return
        }
        let rest = parts.count > 2 ? "/" + parts[2] : "/"
        if rest.contains("/api/webhook/") {
            client.respond(status: 204, headers: Self.cors, body: Data())
            return
        }
        guard let url = URL(string: "\(parts[0])://\(parts[1])\(rest)") else {
            client.respond(status: 400, headers: Self.cors, body: Data("bad url".utf8))
            return
        }
        var upstream = URLRequest(url: url)
        upstream.httpMethod = request.method
        for (key, value) in request.headers where Self.forwarded(key) {
            upstream.setValue(value, forHTTPHeaderField: key)
        }
        upstream.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if request.method != "GET" && request.method != "HEAD" && !request.body.isEmpty {
            upstream.httpBody = request.body
        }
        let task = session.dataTask(with: upstream)
        let id = newId()
        let exchange = ProxyExchange(client: client, task: task, target: url, head: request.method == "HEAD",
                                     id: id, server: self, request: upstream, range: request.headers["range"])
        exchanges[task.taskIdentifier] = exchange
        log("#\(id) \(request.method) \(Self.label(url))\(request.headers["range"].map { " range " + $0 } ?? "") (attivi \(exchanges.count))")
        client.onClose = { [weak exchange] in
            exchange?.clientClosed()
            exchange?.task?.cancel()
        }
        client.onDrain = { [weak exchange] in exchange?.drained() }
        task.resume()
    }

    /// Riapre una richiesta interrotta dal provider (vedi ProxyExchange.completed).
    func reopen(_ exchange: ProxyExchange, with request: URLRequest) {
        let task = session.dataTask(with: request)
        exchange.task = task
        exchanges[task.taskIdentifier] = exchange
        task.resume()
    }

    static func forwarded(_ key: String) -> Bool {
        switch key {
        case "host", "connection", "origin", "referer", "accept-encoding", "content-length", "keep-alive",
             "transfer-encoding", "upgrade", "cookie", "proxy-connection", "te", "expect":
            return false
        default:
            return !key.hasPrefix("sec-")
        }
    }

    // MARK: - URLSessionDataDelegate (sulla coda del server)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let exchange = exchanges[dataTask.taskIdentifier] else {
            completionHandler(.cancel)
            return
        }
        exchange.received(response as? HTTPURLResponse)
        completionHandler(exchange.head ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        exchanges[dataTask.taskIdentifier]?.received(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        exchanges.removeValue(forKey: task.taskIdentifier)?.completed(error)
    }

    // MARK: - Utilità

    static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "ico": return "image/x-icon"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "wasm": return "application/wasm"
        case "txt": return "text/plain; charset=utf-8"
        case "mp4": return "video/mp4"
        default: return "application/octet-stream"
        }
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        default: return "Status"
        }
    }

    /// http(s)://host[:porta]/percorso?query → http://localhost:47615/__p/<schema>/<host[:porta]>/percorso?query
    static func proxied(_ url: URL) -> String {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), let host = parts.percentEncodedHost
        else { return url.absoluteString }
        let port = parts.port.map { ":\($0)" } ?? ""
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        return "http://\(Self.host):\(Self.port)/__p/\(scheme)/\(host)\(port)\(path)\(query)"
    }

    /// URI della playlist risolti rispetto all'URL finale (la WebView vede ancora quello di partenza
    /// dopo un redirect) e instradati dal proxy.
    static func absolutize(_ playlist: String, base: URL) -> String {
        guard let uriAttribute = try? NSRegularExpression(pattern: "URI=\"([^\"]+)\"") else { return playlist }
        return playlist.components(separatedBy: "\n").map { raw -> String in
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if trimmed.hasPrefix("#") {
                let original = line as NSString
                var out = line
                for match in uriAttribute.matches(in: line, range: NSRange(location: 0, length: original.length)).reversed() {
                    let range = match.range(at: 1)
                    if let absolute = URL(string: original.substring(with: range), relativeTo: base) {
                        out = (out as NSString).replacingCharacters(in: range, with: proxied(absolute))
                    }
                }
                return out
            }
            return URL(string: trimmed, relativeTo: base).map(proxied) ?? line
        }.joined(separator: "\n")
    }
}

/// Una connessione dalla WebView: legge la richiesta, poi il server risponde (sempre Connection: close).
final class Client {
    let connection: NWConnection
    unowned let server: LocalServer
    var onClose: (() -> Void)?
    var onDrain: (() -> Void)?
    private(set) var pending = 0
    private var buffer = Data()
    private(set) var closed = false

    init(connection: NWConnection, server: LocalServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.didClose()
            default:
                break
            }
        }
        connection.start(queue: server.queue)
        readHead()
    }

    private func readHead() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            if let data = data { buffer.append(data) }
            if let end = buffer.range(of: Data([13, 10, 13, 10])) {
                parse(headEnd: end.upperBound)
            } else if error != nil || isComplete || buffer.count > 1 << 20 {
                close()
            } else {
                readHead()
            }
        }
    }

    private func parse(headEnd: Data.Index) {
        let headData = buffer.subdata(in: buffer.startIndex..<headEnd)
        let rest = buffer.subdata(in: headEnd..<buffer.endIndex)
        guard let head = String(data: headData, encoding: .utf8) ?? String(data: headData, encoding: .isoLatin1) else {
            close()
            return
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else {
            respond(status: 400, body: Data())
            return
        }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let request = Request(method: String(requestLine[0]).uppercased(), target: String(requestLine[1]),
                              headers: headers, body: rest)
        let length = Int(headers["content-length"] ?? "") ?? 0
        if length > rest.count {
            readBody(request, length: length)
        } else {
            watchClose()
            server.handle(request, self)
        }
    }

    /// Una lettura sempre in attesa: se la WebView abbandona la richiesta (cambio canale, Indietro,
    /// sondaggio dell'app) lo sappiamo subito e chiudiamo anche la connessione verso il provider,
    /// che altrimenti la conta come attiva e rifiuta le successive (407, canalenondisponibile).
    private func watchClose() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self = self, !self.closed else { return }
            if isComplete || error != nil {
                self.close()
            } else {
                self.watchClose()
            }
        }
    }

    private func readBody(_ request: Request, length: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isComplete, error in
            var request = request
            if let data = data { request.body.append(data) }
            if request.body.count >= length {
                watchClose()
                server.handle(request, self)
            } else if error != nil || isComplete {
                close()
            } else {
                readBody(request, length: length)
            }
        }
    }

    func sendHead(status: Int, headers: [(String, String)]) {
        var text = "HTTP/1.1 \(status) \(LocalServer.reason(status))\r\n"
        for (key, value) in headers { text += "\(key): \(value)\r\n" }
        text += "Connection: close\r\n\r\n"
        send(Data(text.utf8))
    }

    func send(_ data: Data) {
        guard !closed, !data.isEmpty else { return }
        pending += data.count
        connection.send(content: data, completion: .contentProcessed { [self] error in
            pending -= data.count
            if error != nil {
                close()
                return
            }
            onDrain?()
        })
    }

    func respond(status: Int, headers: [(String, String)] = [], body: Data, head: Bool = false) {
        var all = headers
        all.append(("Content-Length", String(body.count)))
        sendHead(status: status, headers: all)
        if !head { send(body) }
        finish()
    }

    func finish() {
        guard !closed else { return }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [self] _ in close() })
    }

    func close() {
        connection.cancel()
        didClose()
    }

    private func didClose() {
        guard !closed else { return }
        closed = true
        let callback = onClose
        onClose = nil
        onDrain = nil
        callback?()
    }
}

/// Una richiesta inoltrata al provider: risposta in streaming verso la WebView, con freno se la
/// WebView legge più lentamente di quanto arriva (task sospeso oltre 8 MB in coda, ripreso sotto 2 MB).
final class ProxyExchange {
    static let high = 8 << 20
    static let low = 2 << 20

    let client: Client
    weak var task: URLSessionDataTask?
    let target: URL
    let head: Bool
    let id: Int
    unowned let server: LocalServer
    private let t0 = Date()
    private let request: URLRequest
    private let rangeStart: Int64
    private let rangeEnd: Int64?
    private var finite = false        // file con lunghezza nota: si può riprendere da dove si è interrotto
    private var retries = 0
    private var resuming = false
    private var bytes = 0
    private var status = 0
    private var byClient = false
    private var headSent = false
    private var rewrite = false
    private var response: HTTPURLResponse?
    private var body = Data()
    private var suspended = false

    init(client: Client, task: URLSessionDataTask, target: URL, head: Bool, id: Int, server: LocalServer,
         request: URLRequest, range: String?) {
        self.client = client
        self.task = task
        self.target = target
        self.head = head
        self.id = id
        self.server = server
        self.request = request
        // "bytes=a-b" o "bytes=a-": da dove riprendere se il provider chiude a metà
        var start: Int64 = 0
        var end: Int64? = nil
        if let range = range, range.hasPrefix("bytes="), !range.contains(",") {
            let parts = range.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, let a = Int64(parts[0]) {
                start = a
                end = Int64(parts[1])
            }
        }
        rangeStart = start
        rangeEnd = end
    }

    func clientClosed() {
        byClient = true
    }

    func received(_ response: HTTPURLResponse?) {
        guard let r = response else { return }
        if resuming {
            // ripresa dopo un'interruzione: le intestazioni la WebView le ha già avute
            resuming = false
            server.log("#\(id) ripresa \(retries): http \(r.statusCode)")
            if r.statusCode != 206 { task?.cancel() }
            return
        }
        self.response = response
        status = r.statusCode
        finite = (r.statusCode == 200 || r.statusCode == 206)
            && (r.value(forHTTPHeaderField: "Content-Range") != nil || r.expectedContentLength > 0)
        let moved = r.url.map { $0.host != target.host ? " → " + LocalServer.label($0) : "" } ?? ""
        server.log("#\(id) \(r.statusCode) \(r.mimeType ?? "-") len \(r.value(forHTTPHeaderField: "Content-Length") ?? "-")\(moved)")
        let finalURL = r.url ?? target
        let mime = (r.mimeType ?? "").lowercased()
        let hls = mime.contains("mpegurl") || finalURL.path.lowercased().hasSuffix(".m3u8")
        // Ogni playlist HLS passa dalla riscrittura: URI relativi resi assoluti rispetto all'URL finale
        // (dopo un redirect) e poi instradati dal proxy, perché iOS non carica media http diretti.
        if hls && r.statusCode < 300 && !head {
            rewrite = true
            return
        }
        sendHead(r, length: nil)
    }

    private func sendHead(_ r: HTTPURLResponse, length: Int?) {
        headSent = true
        var headers = LocalServer.cors
        for field in ["Content-Type", "Content-Range", "Accept-Ranges", "Last-Modified", "ETag", "Cache-Control"] {
            if let value = r.value(forHTTPHeaderField: field) { headers.append((field, value)) }
        }
        if let length = length {
            headers.append(("Content-Length", String(length)))
        } else if r.value(forHTTPHeaderField: "Content-Encoding") == nil,
                  let value = r.value(forHTTPHeaderField: "Content-Length") {
            headers.append(("Content-Length", value))
        }
        client.sendHead(status: r.statusCode, headers: headers)
    }

    func received(_ data: Data) {
        bytes += data.count
        if rewrite {
            body.append(data)
            return
        }
        client.send(data)
        if client.pending > Self.high && !suspended {
            suspended = true
            task?.suspend()
        }
    }

    func drained() {
        if suspended && client.pending < Self.low {
            suspended = false
            task?.resume()
        }
    }

    func completed(_ error: Error?) {
        // Il server video del provider a volte chiude a metà ("La connessione è stata persa"): il player
        // di iOS non la regge, quindi riapro dallo stesso byte, fino a 5 volte, senza che la WebView se ne accorga.
        if let error = error, !byClient, headSent, !rewrite, !head, finite, retries < 5,
           (error as NSError).code != NSURLErrorCancelled {
            let next = rangeStart + Int64(bytes)
            if rangeEnd == nil || next <= rangeEnd! {
                retries += 1
                resuming = true
                var again = request
                again.setValue("bytes=\(next)-\(rangeEnd.map { String($0) } ?? "")", forHTTPHeaderField: "Range")
                server.log(String(format: "#%ld interrotta (%@) a %ld KB: riprendo da %lld", id,
                                  error.localizedDescription, bytes / 1024, next))
                server.queue.asyncAfter(deadline: .now() + 0.3) { [self] in
                    if !byClient { server.reopen(self, with: again) }
                }
                return
            }
        }
        let why = byClient ? "chiusa dalla WebView" : (error.map { "errore: " + $0.localizedDescription } ?? "fine")
        server.log(String(format: "#%ld %@ dopo %.1f s, %ld KB, http %ld", id, why, Date().timeIntervalSince(t0), bytes / 1024, status))
        if rewrite, let r = response {
            let text = String(data: body, encoding: .utf8) ?? ""
            let fixed = Data(LocalServer.absolutize(text, base: r.url ?? target).utf8)
            sendHead(r, length: fixed.count)
            client.send(fixed)
        } else if !headSent {
            let message = Data((error?.localizedDescription ?? "errore").utf8)
            client.respond(status: 502, headers: LocalServer.cors, body: message)
            return
        }
        client.finish()
    }
}
