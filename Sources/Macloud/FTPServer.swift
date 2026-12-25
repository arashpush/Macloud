import Foundation
import Network

final class FTPServer: @unchecked Sendable {
    struct Configuration {
        var rootURL: URL
        var shareName: String
        var port: UInt16
        var requireAuth: Bool
        var username: String
        var password: String
    }
    
    private let config: Configuration
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.macloud.ftpserver", qos: .userInitiated)
    
    var onStateChange: ((Bool, String?) -> Void)?
    var onConnectionCountChange: ((Int) -> Void)?
    var onBytesServed: ((Int64) -> Void)?
    var onLog: ((ServerLogEntry) -> Void)?
    
    private let lock = NSLock()
    private var activeClients = 0
    
    init(configuration: Configuration) {
        self.config = configuration
    }
    
    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: config.port) else {
            throw NSError(domain: "Macloud", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid FTP port \(config.port)"])
        }
        
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        
        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: config.shareName, type: "_ftp._tcp")
        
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
        
        listener.newConnectionHandler = { [weak self] conn in
            self?.acceptClient(conn)
        }
        
        self.listener = listener
        listener.start(queue: queue)
    }
    
    func stop() {
        listener?.cancel()
        listener = nil
    }
    
    private func acceptClient(_ connection: NWConnection) {
        lock.lock()
        activeClients += 1
        let count = activeClients
        lock.unlock()
        onConnectionCountChange?(count)
        
        let session = FTPSession(
            connection: connection,
            config: config,
            queue: queue,
            onBytesServed: { [weak self] bytes in self?.onBytesServed?(bytes) },
            onLog: { [weak self] entry in self?.onLog?(entry) },
            onClose: { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.activeClients = max(0, self.activeClients - 1)
                let c = self.activeClients
                self.lock.unlock()
                self.onConnectionCountChange?(c)
            }
        )
        session.start()
    }
}

private final class FTPSession: @unchecked Sendable {
    private let control: NWConnection
    private let config: FTPServer.Configuration
    private let queue: DispatchQueue
    private let onBytesServed: (Int64) -> Void
    private let onLog: (ServerLogEntry) -> Void
    private let onClose: () -> Void
    
    private var currentRelativePath = "/"
    private var pendingUsername: String?
    private var isAuthenticated: Bool
    private var restOffset: Int64 = 0
    private var buffer = Data()
    private var isClosed = false
    
    private var dataListener: NWListener?
    private var dataConnection: NWConnection?
    private var pendingDataCompletion: ((NWConnection) -> Void)?
    
    private let clientIP: String
    
    private static let listDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MMM dd HH:mm"
        return df
    }()
    
    private static let mlsdDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(abbreviation: "GMT")
        df.dateFormat = "yyyyMMddHHmmss"
        return df
    }()
    
    init(
        connection: NWConnection,
        config: FTPServer.Configuration,
        queue: DispatchQueue,
        onBytesServed: @escaping (Int64) -> Void,
        onLog: @escaping (ServerLogEntry) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.control = connection
        self.config = config
        self.queue = queue
        self.onBytesServed = onBytesServed
        self.onLog = onLog
        self.onClose = onClose
        self.isAuthenticated = !config.requireAuth
        if case let .hostPort(host, _) = connection.endpoint {
            self.clientIP = "\(host)"
        } else {
            self.clientIP = "unknown"
        }
    }
    
    func start() {
        control.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.sendControl("220 Macloud FTP Server Ready")
                self?.readLoop()
            case .failed, .cancelled:
                self?.cleanup()
            default:
                break
            }
        }
        control.start(queue: queue)
    }
    
    private func cleanup() {
        guard !isClosed else { return }
        isClosed = true
        dataListener?.cancel()
        dataListener = nil
        dataConnection?.cancel()
        dataConnection = nil
        control.cancel()
        onClose()
    }
    
    private func sendControl(_ line: String) {
        let data = Data((line + "\r\n").utf8)
        control.send(content: data, completion: .contentProcessed { _ in })
    }
    
    private func readLoop() {
        control.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if error != nil {
                self.cleanup()
                return
            }
            if let data {
                self.buffer.append(data)
                self.processBufferedLines()
            }
            if isComplete {
                self.cleanup()
                return
            }
            self.readLoop()
        }
    }
    
    private func processBufferedLines() {
        let newline = Data("\n".utf8)
        while let range = buffer.range(of: newline) {
            let lineData = buffer.subdata(in: 0..<range.lowerBound)
            buffer.removeSubrange(0..<range.upperBound)
            if var line = String(data: lineData, encoding: .utf8) {
                line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n "))
                if !line.isEmpty {
                    handleCommand(line)
                }
            }
        }
    }
    
    private func handleCommand(_ rawLine: String) {
        let parts = rawLine.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let cmdPart = parts.first else { return }
        let cmd = cmdPart.uppercased()
        let arg = parts.count > 1 ? String(parts[1]) : ""
        
        switch cmd {
        case "USER":
            pendingUsername = arg
            if !config.requireAuth {
                isAuthenticated = true
                sendControl("230 Logged in")
            } else {
                sendControl("331 Password required for \(arg)")
            }
            
        case "PASS":
            if !config.requireAuth {
                isAuthenticated = true
                sendControl("230 Logged in")
            } else if pendingUsername == config.username && arg == config.password {
                isAuthenticated = true
                onLog(ServerLogEntry(timestamp: Date(), method: "FTP", path: "LOGIN (\(pendingUsername ?? ""))", statusCode: 230, clientIP: clientIP))
                sendControl("230 User logged in")
            } else {
                isAuthenticated = false
                onLog(ServerLogEntry(timestamp: Date(), method: "FTP", path: "AUTH FAILED", statusCode: 530, clientIP: clientIP))
                sendControl("530 Login incorrect")
            }
            
        case "SYST":
            sendControl("215 UNIX Type: L8")
            
        case "FEAT":
            sendControl("211-Features:\r\n UTF8\r\n SIZE\r\n MDTM\r\n PASV\r\n EPSV\r\n REST STREAM\r\n MLSD\r\n211 End")
            
        case "OPTS":
            if arg.uppercased().hasPrefix("UTF8") {
                sendControl("200 UTF8 set to on")
            } else {
                sendControl("502 Command not implemented")
            }
            
        case "NOOP":
            sendControl("200 NOOP ok")
            
        case "QUIT":
            sendControl("221 Goodbye")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.queue.async { self?.cleanup() }
            }
            
        case "TYPE":
            sendControl("200 Type set to \(arg.uppercased())")
            
        case "ABOR":
            dataConnection?.cancel()
            dataConnection = nil
            dataListener?.cancel()
            dataListener = nil
            sendControl("226 Abort successful")
            
        default:
            guard isAuthenticated else {
                sendControl("530 Please login with USER and PASS")
                return
            }
            handleAuthenticatedCommand(cmd, arg: arg)
        }
    }
    
    private func handleAuthenticatedCommand(_ cmd: String, arg: String) {
        switch cmd {
        case "PWD", "XPWD":
            sendControl("257 \"\(currentRelativePath)\" is current directory")
            
        case "CWD":
            guard let (newRel, url) = resolvePath(arg) else {
                sendControl("550 Directory not found")
                return
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                sendControl("550 Not a directory")
                return
            }
            currentRelativePath = newRel
            sendControl("250 Directory changed to \(currentRelativePath)")
            
        case "CDUP":
            if currentRelativePath != "/" {
                let comps = currentRelativePath.split(separator: "/").dropLast()
                currentRelativePath = "/" + comps.joined(separator: "/")
            }
            sendControl("250 Directory changed to \(currentRelativePath)")
            
        case "SIZE":
            guard let (_, url) = resolvePath(arg) else {
                sendControl("550 File not found")
                return
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber else {
                sendControl("550 Could not get file size")
                return
            }
            sendControl("213 \(size.int64Value)")
            
        case "MDTM":
            guard let (_, url) = resolvePath(arg),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let date = attrs[.modificationDate] as? Date else {
                sendControl("550 File not found")
                return
            }
            sendControl("213 \(Self.mlsdDateFormatter.string(from: date))")
            
        case "REST":
            if let offset = Int64(arg.trimmingCharacters(in: .whitespaces)), offset >= 0 {
                restOffset = offset
                sendControl("350 Restarting at \(offset)")
            } else {
                sendControl("501 Invalid REST offset")
            }
            
        case "PASV":
            openPassiveListener(extended: false)
            
        case "EPSV":
            openPassiveListener(extended: true)
            
        case "LIST", "NLST":
            let targetArg = stripListFlags(arg)
            guard let (rel, url) = resolvePath(targetArg.isEmpty ? "." : targetArg) else {
                sendControl("550 Path not found")
                return
            }
            onLog(ServerLogEntry(timestamp: Date(), method: "FTP", path: "LIST \(rel)", statusCode: 150, clientIP: clientIP))
            sendListing(url: url, mlsd: false)
            
        case "MLSD":
            guard let (rel, url) = resolvePath(arg.isEmpty ? "." : arg) else {
                sendControl("550 Path not found")
                return
            }
            onLog(ServerLogEntry(timestamp: Date(), method: "FTP", path: "MLSD \(rel)", statusCode: 150, clientIP: clientIP))
            sendListing(url: url, mlsd: true)
            
        case "RETR":
            guard let (rel, url) = resolvePath(arg) else {
                sendControl("550 File not found")
                return
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                sendControl("550 Not a regular file")
                return
            }
            onLog(ServerLogEntry(timestamp: Date(), method: "FTP", path: "RETR \(rel)", statusCode: 150, clientIP: clientIP))
            sendFile(url: url)
            
        default:
            sendControl("502 Command \(cmd) not implemented")
        }
    }
    
    private func stripListFlags(_ arg: String) -> String {
        let trimmed = arg.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("-") {
            let parts = trimmed.split(separator: " ", maxSplits: 1)
            return parts.count > 1 ? String(parts[1]) : ""
        }
        return trimmed
    }
    
    private func resolvePath(_ raw: String) -> (String, URL)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let combined: String
        if trimmed.isEmpty || trimmed == "." {
            combined = currentRelativePath
        } else if trimmed.hasPrefix("/") {
            combined = trimmed
        } else {
            combined = (currentRelativePath == "/" ? "" : currentRelativePath) + "/" + trimmed
        }
        
        var stack: [String] = []
        for comp in combined.split(separator: "/") {
            let s = String(comp)
            if s == "." || s.isEmpty { continue }
            if s == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(s)
            }
        }
        
        var url = config.rootURL.standardizedFileURL
        for comp in stack {
            url.appendPathComponent(comp)
        }
        url = url.standardizedFileURL
        
        let rootPath = config.rootURL.standardizedFileURL.path
        let targetPath = url.path
        guard targetPath == rootPath || targetPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else {
            return nil
        }
        
        let rel = "/" + stack.joined(separator: "/")
        return (rel, url)
    }
    
    private func openPassiveListener(extended: Bool) {
        dataListener?.cancel()
        dataConnection?.cancel()
        dataConnection = nil
        pendingDataCompletion = nil
        
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = listener.port?.rawValue {
                    if extended {
                        self.sendControl("229 Entering Extended Passive Mode (|||\(port)|)")
                    } else {
                        let ip = NetworkUtils.primaryLocalIP().split(separator: ".").map(String.init)
                        let ipPart = ip.count == 4 ? ip.joined(separator: ",") : "127,0,0,1"
                        let p1 = port >> 8
                        let p2 = port & 0xFF
                        self.sendControl("227 Entering Passive Mode (\(ipPart),\(p1),\(p2))")
                    }
                } else if case .failed = state {
                    self.sendControl("425 Can't open data connection")
                }
            }
            
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                // Accept only the first data connection
                listener.cancel()
                self.dataListener = nil
                conn.start(queue: self.queue)
                self.dataConnection = conn
                if let completion = self.pendingDataCompletion {
                    self.pendingDataCompletion = nil
                    completion(conn)
                }
            }
            
            self.dataListener = listener
            listener.start(queue: queue)
        } catch {
            sendControl("425 Can't open passive connection")
        }
    }
    
    private func withDataConnection(_ action: @escaping (NWConnection) -> Void) {
        if let conn = dataConnection {
            dataConnection = nil
            action(conn)
        } else if dataListener != nil {
            pendingDataCompletion = action
        } else {
            sendControl("425 Use PASV or EPSV first")
        }
    }
    
    private func sendListing(url: URL, mlsd: Bool) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            sendControl("550 Path not found")
            return
        }
        
        let items: [URL]
        if isDir.boolValue {
            items = (try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        } else {
            items = [url]
        }
        
        let sorted = items.sorted { a, b in
            let aDir = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let bDir = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if aDir != bDir { return aDir }
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
        
        var output = ""
        for item in sorted {
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let itemIsDir = vals?.isDirectory ?? false
            let size = vals?.fileSize ?? 0
            let modDate = vals?.contentModificationDate ?? Date()
            let name = item.lastPathComponent
            
            if mlsd {
                let typeStr = itemIsDir ? "dir" : "file"
                let modStr = Self.mlsdDateFormatter.string(from: modDate)
                if itemIsDir {
                    output += "type=\(typeStr);modify=\(modStr); \(name)\r\n"
                } else {
                    output += "type=\(typeStr);size=\(size);modify=\(modStr); \(name)\r\n"
                }
            } else {
                let perms = itemIsDir ? "drwxr-xr-x" : "-rw-r--r--"
                let dateStr = Self.listDateFormatter.string(from: modDate)
                output += "\(perms) 1 macloud staff \(size) \(dateStr) \(name)\r\n"
            }
        }
        
        sendControl("150 Opening data connection for directory list")
        let payload = Data(output.utf8)
        withDataConnection { [weak self] conn in
            conn.send(content: payload, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
                self?.sendControl("226 Transfer complete")
            })
        }
    }
    
    private func sendFile(url: URL) {
        let offset = restOffset
        restOffset = 0
        
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              let handle = try? FileHandle(forReadingFrom: url) else {
            sendControl("550 Cannot open file")
            return
        }
        
        if offset > 0 {
            do {
                try handle.seek(toOffset: UInt64(offset))
            } catch {
                try? handle.close()
                sendControl("550 Invalid offset")
                return
            }
        }
        
        let remaining = max(0, fileSize - offset)
        sendControl("150 Opening binary mode data connection (\(remaining) bytes)")
        
        withDataConnection { [weak self] conn in
            self?.streamChunks(handle: handle, remaining: remaining, on: conn)
        }
    }
    
    private func streamChunks(handle: FileHandle, remaining: Int64, on conn: NWConnection) {
        if remaining <= 0 {
            try? handle.close()
            conn.send(content: nil, contentContext: .defaultMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                conn.cancel()
                self?.sendControl("226 Transfer complete")
            })
            return
        }
        
        let chunkSize = Int(min(262_144, remaining))
        guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
            try? handle.close()
            conn.cancel()
            sendControl("226 Transfer complete")
            return
        }
        
        let nextRemaining = remaining - Int64(chunk.count)
        onBytesServed(Int64(chunk.count))
        
        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                self?.sendControl("426 Connection closed; transfer aborted")
                return
            }
            self?.streamChunks(handle: handle, remaining: nextRemaining, on: conn)
        })
    }
}
