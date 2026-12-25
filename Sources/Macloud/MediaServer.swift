import Foundation
import Network
import UniformTypeIdentifiers

struct ServerLogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let path: String
    let statusCode: Int
    let clientIP: String
}

final class MediaServer: @unchecked Sendable {
    struct Configuration {
        var rootURL: URL
        var shareName: String
        var port: UInt16
        var requireAuth: Bool
        var username: String
        var password: String
        var dlnaEnabled: Bool = false
        var dlnaUDN: String = ""
    }
    
    private let config: Configuration
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.macloud.mediaserver", qos: .userInitiated)
    private let lock = NSLock()
    private var activeConnectionCount = 0
    
    var onStateChange: ((Bool, String?) -> Void)?
    var onConnectionCountChange: ((Int) -> Void)?
    var onBytesServed: ((Int64) -> Void)?
    var onLog: ((ServerLogEntry) -> Void)?
    
    private static let httpDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(abbreviation: "GMT")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return df
    }()
    
    init(configuration: Configuration) {
        self.config = configuration
    }
    
    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: config.port) else {
            throw NSError(domain: "Macloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port number \(config.port)"])
        }
        
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        
        let listener = try NWListener(using: parameters, on: nwPort)
        listener.service = NWListener.Service(name: config.shareName, type: "_webdav._tcp")
        
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onStateChange?(true, nil)
            case .failed(let error):
                self.onStateChange?(false, error.localizedDescription)
                self.stop()
            case .cancelled:
                self.onStateChange?(false, nil)
            default:
                break
            }
        }
        
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }
        
        self.listener = listener
        listener.start(queue: queue)
    }
    
    func stop() {
        listener?.cancel()
        listener = nil
    }
    
    private func incrementConnections() {
        lock.lock()
        activeConnectionCount += 1
        let count = activeConnectionCount
        lock.unlock()
        onConnectionCountChange?(count)
    }
    
    private func decrementConnections() {
        lock.lock()
        activeConnectionCount = max(0, activeConnectionCount - 1)
        let count = activeConnectionCount
        lock.unlock()
        onConnectionCountChange?(count)
    }
    
    private func handleNewConnection(_ connection: NWConnection) {
        incrementConnections()
        
        let clientIP: String
        if case let .hostPort(host, _) = connection.endpoint {
            clientIP = "\(host)"
        } else {
            clientIP = "unknown"
        }
        
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.decrementConnections()
            default:
                break
            }
        }
        
        connection.start(queue: queue)
        receiveRequest(on: connection, accumulated: Data(), clientIP: clientIP)
    }
    
    private func receiveRequest(on connection: NWConnection, accumulated: Data, clientIP: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                _ = error
                connection.cancel()
                return
            }
            
            var buffer = accumulated
            if let data {
                buffer.append(data)
            }
            
            // Check for end of HTTP headers
            let separator = Data("\r\n\r\n".utf8)
            if let range = buffer.range(of: separator) {
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                let bodyAlready = buffer.subdata(in: range.upperBound..<buffer.count)
                if let headerString = String(data: headerData, encoding: .utf8) {
                    self.readBodyIfNeededAndProcess(headerString: headerString, initialBody: bodyAlready, connection: connection, clientIP: clientIP)
                } else {
                    self.sendSimpleResponse(on: connection, status: "400 Bad Request", body: "Invalid request encoding")
                }
                return
            }
            
            if buffer.count > 65536 {
                self.sendSimpleResponse(on: connection, status: "431 Request Header Fields Too Large", body: "Headers too large")
                return
            }
            
            if isComplete {
                connection.cancel()
                return
            }
            
            self.receiveRequest(on: connection, accumulated: buffer, clientIP: clientIP)
        }
    }
    
    private func readBodyIfNeededAndProcess(headerString: String, initialBody: Data, connection: NWConnection, clientIP: String) {
        var contentLength = 0
        for line in headerString.components(separatedBy: "\r\n").dropFirst() {
            if line.lowercased().hasPrefix("content-length:") {
                let val = String(line.dropFirst(15)).trimmingCharacters(in: .whitespaces)
                contentLength = min(262_144, max(0, Int(val) ?? 0))
            }
        }
        
        if initialBody.count >= contentLength {
            let bodyData = initialBody.prefix(contentLength)
            processHTTPRequest(headerString: headerString, bodyData: Data(bodyData), connection: connection, clientIP: clientIP)
            return
        }
        
        let remaining = contentLength - initialBody.count
        connection.receive(minimumIncompleteLength: remaining, maximumLength: remaining) { [weak self] data, _, _, _ in
            guard let self else { return }
            var fullBody = initialBody
            if let data { fullBody.append(data) }
            self.processHTTPRequest(headerString: headerString, bodyData: fullBody, connection: connection, clientIP: clientIP)
        }
    }
    
    private func processHTTPRequest(headerString: String, bodyData: Data, connection: NWConnection, clientIP: String) {
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(on: connection, status: "400 Bad Request", body: "Empty request")
            return
        }
        
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else {
            sendSimpleResponse(on: connection, status: "400 Bad Request", body: "Malformed request line")
            return
        }
        
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colonIndex = line.firstIndex(of: ":") {
                let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        
        // DLNA / UPnP endpoints
        if config.dlnaEnabled {
            if method == "GET" && rawTarget == "/dlna/device.xml" {
                sendDLNADeviceXML(on: connection, clientIP: clientIP)
                return
            }
            if method == "GET" && rawTarget == "/dlna/cds.xml" {
                sendDLNACDSXML(on: connection, clientIP: clientIP)
                return
            }
            if method == "POST" && rawTarget == "/dlna/control" {
                handleDLNAControl(bodyData: bodyData, on: connection, clientIP: clientIP)
                return
            }
        }
        
        // Check Authentication (skip if DLNA is enabled so TV can stream media URLs)
        if config.requireAuth && !config.dlnaEnabled {
            guard isAuthorized(headers["authorization"]) else {
                logRequest(method: method, path: rawTarget, status: 401, clientIP: clientIP)
                sendUnauthorized(on: connection)
                return
            }
        }
        
        // Resolve path safely
        guard let resolvedURL = resolveSafeURL(for: rawTarget) else {
            logRequest(method: method, path: rawTarget, status: 403, clientIP: clientIP)
            sendSimpleResponse(on: connection, status: "403 Forbidden", body: "Access denied")
            return
        }
        
        switch method {
        case "OPTIONS":
            logRequest(method: method, path: rawTarget, status: 200, clientIP: clientIP)
            sendOptions(on: connection)
            
        case "PROPFIND":
            let depth = headers["depth"] ?? "1"
            handlePropfind(url: resolvedURL, rawTarget: rawTarget, depth: depth, on: connection, clientIP: clientIP)
            
        case "GET", "HEAD":
            let isHead = (method == "HEAD")
            handleGetOrHead(url: resolvedURL, rawTarget: rawTarget, rangeHeader: headers["range"], isHead: isHead, on: connection, clientIP: clientIP)
            
        default:
            logRequest(method: method, path: rawTarget, status: 405, clientIP: clientIP)
            sendSimpleResponse(on: connection, status: "405 Method Not Allowed", body: "Read-only share", extraHeaders: ["Allow: OPTIONS, GET, HEAD, PROPFIND"])
        }
    }
    
    private func isAuthorized(_ authHeader: String?) -> Bool {
        guard let authHeader, authHeader.lowercased().hasPrefix("basic ") else {
            return false
        }
        let base64Part = String(authHeader.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        guard let data = Data(base64Encoded: base64Part),
              let credentials = String(data: data, encoding: .utf8),
              let colonIndex = credentials.firstIndex(of: ":") else {
            return false
        }
        let user = String(credentials[..<colonIndex])
        let pass = String(credentials[credentials.index(after: colonIndex)...])
        return user == config.username && pass == config.password
    }
    
    private func resolveSafeURL(for rawTarget: String) -> URL? {
        // Strip query string if present
        let pathOnly: String
        if let qIndex = rawTarget.firstIndex(of: "?") {
            pathOnly = String(rawTarget[..<qIndex])
        } else {
            pathOnly = rawTarget
        }
        
        // If full URL was passed (e.g. http://host/path), extract path
        var cleanPath = pathOnly
        if cleanPath.hasPrefix("http://") || cleanPath.hasPrefix("https://"),
           let parsed = URL(string: cleanPath) {
            cleanPath = parsed.path
        }
        
        let decoded = cleanPath.removingPercentEncoding ?? cleanPath
        let components = decoded.split(separator: "/").map(String.init)
        
        // Prevent path traversal
        if components.contains("..") {
            return nil
        }
        
        var targetURL = config.rootURL.standardizedFileURL
        for component in components where !component.isEmpty && component != "." {
            targetURL.appendPathComponent(component)
        }
        targetURL = targetURL.standardizedFileURL
        
        let rootPath = config.rootURL.standardizedFileURL.path
        let targetPath = targetURL.path
        guard targetPath == rootPath || targetPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            return nil
        }
        return targetURL
    }
    
    private func sendUnauthorized(on connection: NWConnection) {
        let realm = config.shareName.replacingOccurrences(of: "\"", with: "")
        let response = "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"\(realm)\"\r\nContent-Length: 12\r\nConnection: close\r\n\r\nUnauthorized"
        sendAndClose(Data(response.utf8), on: connection)
    }
    
    private func sendOptions(on connection: NWConnection) {
        let headers = [
            "HTTP/1.1 200 OK",
            "DAV: 1, 2",
            "Allow: OPTIONS, GET, HEAD, PROPFIND",
            "MS-Author-Via: DAV",
            "Accept-Ranges: bytes",
            "Content-Length: 0",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        sendAndClose(Data(headers.utf8), on: connection)
    }
    
    private func handlePropfind(url: URL, rawTarget: String, depth: String, on connection: NWConnection, clientIP: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            logRequest(method: "PROPFIND", path: rawTarget, status: 404, clientIP: clientIP)
            sendSimpleResponse(on: connection, status: "404 Not Found", body: "Not Found")
            return
        }
        
        var responsesXML = ""
        let baseHref = normalizedHref(for: url, isDirectory: isDir.boolValue)
        responsesXML += propfindResponseXML(for: url, href: baseHref, isDirectory: isDir.boolValue)
        
        if isDir.boolValue && depth != "0" {
            if let contents = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey],
                options: [.skipsHiddenFiles]
            ) {
                let sorted = sortItems(contents)
                for item in sorted {
                    let itemIsDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    let itemHref = normalizedHref(for: item, isDirectory: itemIsDir)
                    responsesXML += propfindResponseXML(for: item, href: itemHref, isDirectory: itemIsDir)
                }
            }
        }
        
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
        \(responsesXML)
        </D:multistatus>
        """
        
        let bodyData = Data(xml.utf8)
        let header = [
            "HTTP/1.1 207 Multi-Status",
            "Content-Type: application/xml; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        
        var packet = Data(header.utf8)
        packet.append(bodyData)
        logRequest(method: "PROPFIND", path: rawTarget, status: 207, clientIP: clientIP)
        sendAndClose(packet, on: connection)
    }
    
    private func normalizedHref(for url: URL, isDirectory: Bool) -> String {
        let rootComponents = config.rootURL.standardizedFileURL.pathComponents
        let itemComponents = url.standardizedFileURL.pathComponents
        let relative = itemComponents.dropFirst(rootComponents.count)
        let encoded = relative.map { component in
            component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? component
        }.joined(separator: "/")
        
        var href = "/" + encoded
        if isDirectory && !href.hasSuffix("/") {
            href += "/"
        }
        return href
    }
    
    private func propfindResponseXML(for url: URL, href: String, isDirectory: Bool) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let modDate = values?.contentModificationDate ?? Date()
        let dateString = Self.httpDateFormatter.string(from: modDate)
        let displayName = xmlEscape(url.lastPathComponent)
        
        if isDirectory {
            return """
            <D:response>
              <D:href>\(xmlEscape(href))</D:href>
              <D:propstat>
                <D:prop>
                  <D:displayname>\(displayName)</D:displayname>
                  <D:resourcetype><D:collection/></D:resourcetype>
                  <D:getlastmodified>\(dateString)</D:getlastmodified>
                </D:prop>
                <D:status>HTTP/1.1 200 OK</D:status>
              </D:propstat>
            </D:response>
            """
        } else {
            let size = values?.fileSize ?? 0
            let mime = mimeType(for: url)
            return """
            <D:response>
              <D:href>\(xmlEscape(href))</D:href>
              <D:propstat>
                <D:prop>
                  <D:displayname>\(displayName)</D:displayname>
                  <D:resourcetype/>
                  <D:getcontentlength>\(size)</D:getcontentlength>
                  <D:getcontenttype>\(xmlEscape(mime))</D:getcontenttype>
                  <D:getlastmodified>\(dateString)</D:getlastmodified>
                </D:prop>
                <D:status>HTTP/1.1 200 OK</D:status>
              </D:propstat>
            </D:response>
            """
        }
    }
    
    private func handleGetOrHead(url: URL, rawTarget: String, rangeHeader: String?, isHead: Bool, on connection: NWConnection, clientIP: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            logRequest(method: isHead ? "HEAD" : "GET", path: rawTarget, status: 404, clientIP: clientIP)
            sendSimpleResponse(on: connection, status: "404 Not Found", body: "Not Found")
            return
        }
        
        if isDir.boolValue {
            sendDirectoryHTML(url: url, rawTarget: rawTarget, isHead: isHead, on: connection, clientIP: clientIP)
            return
        }
        
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let fileSizeNum = attrs[.size] as? NSNumber else {
            logRequest(method: isHead ? "HEAD" : "GET", path: rawTarget, status: 500, clientIP: clientIP)
            sendSimpleResponse(on: connection, status: "500 Internal Server Error", body: "Cannot read file size")
            return
        }
        
        let totalSize = fileSizeNum.int64Value
        let mime = mimeType(for: url)
        
        var startByte: Int64 = 0
        var endByte: Int64 = max(0, totalSize - 1)
        var isPartial = false
        
        if let rangeHeader, totalSize > 0, let parsedRange = parseByteRange(rangeHeader, totalSize: totalSize) {
            startByte = parsedRange.lowerBound
            endByte = parsedRange.upperBound
            isPartial = true
        } else if rangeHeader != nil, totalSize > 0 {
            // Invalid range
            let header = [
                "HTTP/1.1 416 Range Not Satisfiable",
                "Content-Range: bytes */\(totalSize)",
                "Content-Length: 0",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            logRequest(method: isHead ? "HEAD" : "GET", path: rawTarget, status: 416, clientIP: clientIP)
            sendAndClose(Data(header.utf8), on: connection)
            return
        }
        
        let contentLength = totalSize == 0 ? 0 : (endByte - startByte + 1)
        let statusCode = isPartial ? 206 : 200
        let statusLine = isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK"
        
        var headerLines = [
            statusLine,
            "Content-Type: \(mime)",
            "Accept-Ranges: bytes",
            "Content-Length: \(contentLength)",
            "Connection: close"
        ]
        if isPartial {
            headerLines.append("Content-Range: bytes \(startByte)-\(endByte)/\(totalSize)")
        }
        headerLines.append("")
        headerLines.append("")
        
        logRequest(method: isHead ? "HEAD" : "GET", path: rawTarget, status: statusCode, clientIP: clientIP)
        
        let headerData = Data(headerLines.joined(separator: "\r\n").utf8)
        if isHead || contentLength == 0 {
            sendAndClose(headerData, on: connection)
            return
        }
        
        guard let fileHandle = try? FileHandle(forReadingFrom: url) else {
            sendSimpleResponse(on: connection, status: "500 Internal Server Error", body: "Cannot open file")
            return
        }
        
        do {
            try fileHandle.seek(toOffset: UInt64(startByte))
        } catch {
            try? fileHandle.close()
            connection.cancel()
            return
        }
        
        connection.send(content: headerData, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? fileHandle.close()
                connection.cancel()
                return
            }
            self?.streamFileChunks(handle: fileHandle, remaining: contentLength, on: connection)
        })
    }
    
    private func streamFileChunks(handle: FileHandle, remaining: Int64, on connection: NWConnection) {
        if remaining <= 0 {
            try? handle.close()
            connection.send(content: nil, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        
        let chunkSize = Int(min(262_144, remaining)) // 256 KB chunks
        let data: Data?
        do {
            data = try handle.read(upToCount: chunkSize)
        } catch {
            try? handle.close()
            connection.cancel()
            return
        }
        
        guard let chunk = data, !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        
        let nextRemaining = remaining - Int64(chunk.count)
        let bytesCount = Int64(chunk.count)
        onBytesServed?(bytesCount)
        
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.streamFileChunks(handle: handle, remaining: nextRemaining, on: connection)
        })
    }
    
    private func sendDirectoryHTML(url: URL, rawTarget: String, isHead: Bool, on connection: NWConnection, clientIP: String) {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        
        let sorted = sortItems(contents)
        let currentHref = normalizedHref(for: url, isDirectory: true)
        
        var rows = ""
        if url.standardizedFileURL != config.rootURL.standardizedFileURL {
            rows += "<tr><td><a href=\"../\">📁 .. (Parent Directory)</a></td><td>—</td></tr>\n"
        }
        
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        
        for item in sorted {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let itemIsDir = values?.isDirectory ?? false
            let name = item.lastPathComponent
            let encodedName = (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name) + (itemIsDir ? "/" : "")
            let icon = itemIsDir ? "📁" : "🎬"
            let sizeStr = itemIsDir ? "Folder" : formatter.string(fromByteCount: Int64(values?.fileSize ?? 0))
            rows += "<tr><td><a href=\"\(encodedName)\">\(icon) \(htmlEscape(name))\(itemIsDir ? "/" : "")</a></td><td>\(sizeStr)</td></tr>\n"
        }
        
        let html = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(htmlEscape(config.shareName)) - \(htmlEscape(currentHref))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #111317; color: #f3f4f6; margin: 24px; }
          h1 { font-size: 20px; margin-bottom: 16px; }
          table { width: 100%; border-collapse: collapse; max-width: 900px; }
          th, td { text-align: left; padding: 10px 12px; border-bottom: 1px solid #262932; }
          th { color: #9ca3af; font-weight: 600; font-size: 13px; }
          a { color: #60a5fa; text-decoration: none; }
          a:hover { text-decoration: underline; }
        </style>
        </head>
        <body>
        <h1>\(htmlEscape(config.shareName)) &mdash; \(htmlEscape(currentHref))</h1>
        <table>
          <thead><tr><th>Name</th><th>Size</th></tr></thead>
          <tbody>
          \(rows)
          </tbody>
        </table>
        </body>
        </html>
        """
        
        let bodyData = Data(html.utf8)
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        
        logRequest(method: isHead ? "HEAD" : "GET", path: rawTarget, status: 200, clientIP: clientIP)
        
        if isHead {
            sendAndClose(Data(header.utf8), on: connection)
        } else {
            var packet = Data(header.utf8)
            packet.append(bodyData)
            sendAndClose(packet, on: connection)
        }
    }
    
    private func parseByteRange(_ header: String, totalSize: Int64) -> ClosedRange<Int64>? {
        let lower = header.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.hasPrefix("bytes=") else { return nil }
        let spec = String(lower.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        
        if parts[0].isEmpty {
            // Suffix range: bytes=-500
            guard let suffix = Int64(parts[1]), suffix > 0 else { return nil }
            let start = max(0, totalSize - suffix)
            return start...(totalSize - 1)
        } else if parts[1].isEmpty {
            // Open-ended range: bytes=1024-
            guard let start = Int64(parts[0]), start >= 0, start < totalSize else { return nil }
            return start...(totalSize - 1)
        } else {
            guard let start = Int64(parts[0]), let end = Int64(parts[1]),
                  start >= 0, start <= end, start < totalSize else { return nil }
            return start...min(end, totalSize - 1)
        }
    }
    
    private func sortItems(_ items: [URL]) -> [URL] {
        items.sorted { a, b in
            let aDir = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let bDir = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if aDir != bDir { return aDir }
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
    }
    
    private func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mkv": return "video/x-matroska"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "avi": return "video/x-msvideo"
        case "webm": return "video/webm"
        case "ts", "m2ts": return "video/mp2t"
        case "mp3": return "audio/mpeg"
        case "flac": return "audio/flac"
        case "aac", "m4a": return "audio/mp4"
        case "srt": return "application/x-subrip"
        case "vtt": return "text/vtt"
        case "ass", "ssa": return "text/plain"
        default:
            if let utType = UTType(filenameExtension: ext), let mime = utType.preferredMIMEType {
                return mime
            }
            return "application/octet-stream"
        }
    }
    
    private func sendSimpleResponse(on connection: NWConnection, status: String, body: String, extraHeaders: [String] = []) {
        let bodyData = Data(body.utf8)
        var lines = [
            "HTTP/1.1 \(status)",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Length: \(bodyData.count)",
            "Connection: close"
        ]
        lines.append(contentsOf: extraHeaders)
        lines.append("")
        lines.append("")
        
        var packet = Data(lines.joined(separator: "\r\n").utf8)
        packet.append(bodyData)
        sendAndClose(packet, on: connection)
    }
    
    private func sendAndClose(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
    
    private func logRequest(method: String, path: String, status: Int, clientIP: String) {
        onLog?(ServerLogEntry(timestamp: Date(), method: method, path: path, statusCode: status, clientIP: clientIP))
    }
    
    private func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }
    
    private func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }
    
    // MARK: - DLNA / UPnP MediaServer
    private func sendXMLResponse(_ xml: String, on connection: NWConnection) {
        let body = Data(xml.utf8)
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/xml; charset=utf-8",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var packet = Data(header.utf8)
        packet.append(body)
        sendAndClose(packet, on: connection)
    }
    
    private func sendDLNADeviceXML(on connection: NWConnection, clientIP: String) {
        logRequest(method: "DLNA", path: "/dlna/device.xml", status: 200, clientIP: clientIP)
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <specVersion><major>1</major><minor>0</minor></specVersion>
          <device>
            <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>
            <friendlyName>\(xmlEscape(config.shareName))</friendlyName>
            <manufacturer>Macloud</manufacturer>
            <modelName>Macloud Media Server</modelName>
            <modelNumber>1.0</modelNumber>
            <UDN>\(xmlEscape(config.dlnaUDN))</UDN>
            <serviceList>
              <service>
                <serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>
                <serviceId>urn:upnp-org:serviceId:ContentDirectory</serviceId>
                <SCPDURL>/dlna/cds.xml</SCPDURL>
                <controlURL>/dlna/control</controlURL>
                <eventSubURL>/dlna/event</eventSubURL>
              </service>
            </serviceList>
          </device>
        </root>
        """
        sendXMLResponse(xml, on: connection)
    }
    
    private func sendDLNACDSXML(on connection: NWConnection, clientIP: String) {
        logRequest(method: "DLNA", path: "/dlna/cds.xml", status: 200, clientIP: clientIP)
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <scpd xmlns="urn:schemas-upnp-org:service-1-0">
          <specVersion><major>1</major><minor>0</minor></specVersion>
          <actionList>
            <action>
              <name>Browse</name>
              <argumentList>
                <argument><name>ObjectID</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_ObjectID</relatedStateVariable></argument>
                <argument><name>BrowseFlag</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_BrowseFlag</relatedStateVariable></argument>
                <argument><name>Filter</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Filter</relatedStateVariable></argument>
                <argument><name>StartingIndex</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Index</relatedStateVariable></argument>
                <argument><name>RequestedCount</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
                <argument><name>SortCriteria</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_SortCriteria</relatedStateVariable></argument>
                <argument><name>Result</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Result</relatedStateVariable></argument>
                <argument><name>NumberReturned</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
                <argument><name>TotalMatches</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
                <argument><name>UpdateID</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_UpdateID</relatedStateVariable></argument>
              </argumentList>
            </action>
          </actionList>
          <serviceStateTable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_ObjectID</name><dataType>string</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_BrowseFlag</name><dataType>string</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_Filter</name><dataType>string</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_Index</name><dataType>ui4</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_Count</name><dataType>ui4</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_SortCriteria</name><dataType>string</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_Result</name><dataType>string</dataType></stateVariable>
            <stateVariable sendEvents="no"><name>A_ARG_TYPE_UpdateID</name><dataType>ui4</dataType></stateVariable>
          </serviceStateTable>
        </scpd>
        """
        sendXMLResponse(xml, on: connection)
    }
    
    private func handleDLNAControl(bodyData: Data, on connection: NWConnection, clientIP: String) {
        let bodyStr = String(data: bodyData, encoding: .utf8) ?? ""
        let objectID = extractXMLTag("ObjectID", from: bodyStr) ?? "0"
        let relPath = (objectID == "0" || objectID.isEmpty) ? "/" : objectID
        
        guard let targetURL = resolveSafeURL(for: relPath) else {
            sendSimpleResponse(on: connection, status: "404 Not Found", body: "Not Found")
            return
        }
        
        logRequest(method: "DLNA", path: "Browse \(relPath)", status: 200, clientIP: clientIP)
        
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: targetURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let sorted = sortItems(contents)
        
        let ip = NetworkUtils.primaryLocalIP()
        var didlItems = ""
        
        for item in sorted {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let name = item.lastPathComponent
            let childHref = normalizedHref(for: item, isDirectory: isDir)
            let parentID = xmlEscape(objectID)
            
            if isDir {
                didlItems += """
                <container id="\(xmlEscape(childHref))" parentID="\(parentID)" restricted="1">
                  <dc:title>\(xmlEscape(name))</dc:title>
                  <upnp:class>object.container.storageFolder</upnp:class>
                </container>
                """
            } else {
                let size = values?.fileSize ?? 0
                let mime = mimeType(for: item)
                let upnpClass: String
                if mime.hasPrefix("video/") {
                    upnpClass = "object.item.videoItem"
                } else if mime.hasPrefix("audio/") {
                    upnpClass = "object.item.audioItem.musicTrack"
                } else if mime.hasPrefix("image/") {
                    upnpClass = "object.item.imageItem.photo"
                } else {
                    upnpClass = "object.item"
                }
                let fileURL = "http://\(ip):\(config.port)\(childHref)"
                didlItems += """
                <item id="\(xmlEscape(childHref))" parentID="\(parentID)" restricted="1">
                  <dc:title>\(xmlEscape(name))</dc:title>
                  <upnp:class>\(upnpClass)</upnp:class>
                  <res protocolInfo="http-get:*:\(xmlEscape(mime)):*" size="\(size)">\(xmlEscape(fileURL))</res>
                </item>
                """
            }
        }
        
        let didl = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">\(didlItems)</DIDL-Lite>
        """
        
        let soapResponse = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:BrowseResponse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
              <Result>\(xmlEscape(didl))</Result>
              <NumberReturned>\(sorted.count)</NumberReturned>
              <TotalMatches>\(sorted.count)</TotalMatches>
              <UpdateID>1</UpdateID>
            </u:BrowseResponse>
          </s:Body>
        </s:Envelope>
        """
        sendXMLResponse(soapResponse, on: connection)
    }
    
    private func extractXMLTag(_ tag: String, from xml: String) -> String? {
        guard let startRange = xml.range(of: "<\(tag)>"),
              let endRange = xml.range(of: "</\(tag)>", range: startRange.upperBound..<xml.endIndex) else {
            return nil
        }
        return String(xml[startRange.upperBound..<endRange.lowerBound])
    }
}
