import Foundation
import Darwin

final class SSDPResponder: @unchecked Sendable {
    private let shareName: String
    private let httpPort: UInt16
    private let udn: String
    private var sock: Int32 = -1
    private var isRunning = false
    private let queue = DispatchQueue(label: "com.macloud.ssdp", qos: .utility)
    
    init(shareName: String, httpPort: UInt16) {
        self.shareName = shareName
        self.httpPort = httpPort
        self.udn = "uuid:7a9f4b20-6c8e-4d11-9b32-\(String(format: "%012x", abs(shareName.hashValue) & 0xFFFFFFFFFFFF))"
    }
    
    var deviceUDN: String { udn }
    
    func start() {
        stop()
        
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(1900).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return
        }
        
        var mreq = ip_mreq()
        mreq.imr_multiaddr.s_addr = inet_addr("239.255.255.250")
        mreq.imr_interface.s_addr = INADDR_ANY.bigEndian
        setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))
        
        // 1s receive timeout so stop() exits cleanly
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        
        self.sock = fd
        self.isRunning = true
        
        queue.async { [weak self] in
            self?.sendNotify(alive: true)
            self?.listenLoop()
        }
    }
    
    func stop() {
        guard isRunning else { return }
        isRunning = false
        if sock >= 0 {
            sendNotify(alive: false)
            Darwin.close(sock)
            sock = -1
        }
    }
    
    private func listenLoop() {
        var buf = [UInt8](repeating: 0, count: 4096)
        while isRunning && sock >= 0 {
            var senderAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &senderAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.recvfrom(sock, &buf, buf.count, 0, $0, &addrLen)
                }
            }
            if received > 0, let msg = String(bytes: buf[0..<received], encoding: .utf8) {
                if msg.uppercased().contains("M-SEARCH") {
                    handleMSearch(msg, to: senderAddr)
                }
            }
        }
    }
    
    private func handleMSearch(_ msg: String, to target: sockaddr_in) {
        let lines = msg.components(separatedBy: "\r\n")
        var st = "ssdp:all"
        for line in lines {
            if line.lowercased().hasPrefix("st:") {
                st = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        
        let supported = [
            "ssdp:all",
            "upnp:rootdevice",
            "urn:schemas-upnp-org:device:MediaServer:1",
            "urn:schemas-upnp-org:service:ContentDirectory:1",
            udn
        ]
        guard supported.contains(st) else { return }
        
        let ip = NetworkUtils.primaryLocalIP()
        let location = "http://\(ip):\(httpPort)/dlna/device.xml"
        let usn = (st == "upnp:rootdevice") ? "\(udn)::upnp:rootdevice" :
                  (st == udn ? udn : "\(udn)::\(st)")
        
        let response = [
            "HTTP/1.1 200 OK",
            "CACHE-CONTROL: max-age=1800",
            "EXT:",
            "LOCATION: \(location)",
            "SERVER: macOS/15 UPnP/1.0 Macloud/1.0",
            "ST: \(st == "ssdp:all" ? "urn:schemas-upnp-org:device:MediaServer:1" : st)",
            "USN: \(usn)",
            "",
            ""
        ].joined(separator: "\r\n")
        
        let data = Array(response.utf8)
        var dest = target
        withUnsafePointer(to: &dest) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = Darwin.sendto(sock, data, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    
    private func sendNotify(alive: Bool) {
        guard sock >= 0 else { return }
        let ip = NetworkUtils.primaryLocalIP()
        let location = "http://\(ip):\(httpPort)/dlna/device.xml"
        let nts = alive ? "ssdp:alive" : "ssdp:byebye"
        
        let targets = [
            ("upnp:rootdevice", "\(udn)::upnp:rootdevice"),
            (udn, udn),
            ("urn:schemas-upnp-org:device:MediaServer:1", "\(udn)::urn:schemas-upnp-org:device:MediaServer:1"),
            ("urn:schemas-upnp-org:service:ContentDirectory:1", "\(udn)::urn:schemas-upnp-org:service:ContentDirectory:1")
        ]
        
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = in_port_t(1900).bigEndian
        dest.sin_addr.s_addr = inet_addr("239.255.255.250")
        
        for (nt, usn) in targets {
            let msg = [
                "NOTIFY * HTTP/1.1",
                "HOST: 239.255.255.250:1900",
                "CACHE-CONTROL: max-age=1800",
                "LOCATION: \(location)",
                "NT: \(nt)",
                "NTS: \(nts)",
                "SERVER: macOS/15 UPnP/1.0 Macloud/1.0",
                "USN: \(usn)",
                "",
                ""
            ].joined(separator: "\r\n")
            let data = Array(msg.utf8)
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = Darwin.sendto(sock, data, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
