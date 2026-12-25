import Foundation
import Darwin

enum NetworkUtils {
    struct InterfaceAddress: Identifiable, Hashable {
        let id: String
        let name: String
        let ip: String
        
        var displayName: String {
            if name == "en0" { return "Wi-Fi / Primary (\(ip))" }
            return "\(name) (\(ip))"
        }
    }
    
    static func localIPv4Addresses() -> [InterfaceAddress] {
        var addresses: [InterfaceAddress] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return addresses
        }
        defer { freeifaddrs(ifaddr) }
        
        var ptr = firstAddr
        while true {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                // Skip loopback
                if name != "lo0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let saLen = socklen_t(interface.ifa_addr.pointee.sa_len)
                    if getnameinfo(interface.ifa_addr, saLen, &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("169.254.") { // skip link-local
                            addresses.append(InterfaceAddress(id: "\(name)-\(ip)", name: name, ip: ip))
                        }
                    }
                }
            }
            if let next = interface.ifa_next {
                ptr = next
            } else {
                break
            }
        }
        
        // Sort en0 first, then other en*, then others
        return addresses.sorted { a, b in
            if a.name == "en0" && b.name != "en0" { return true }
            if b.name == "en0" && a.name != "en0" { return false }
            return a.name < b.name
        }
    }
    
    static func primaryLocalIP() -> String {
        localIPv4Addresses().first?.ip ?? "127.0.0.1"
    }
}
