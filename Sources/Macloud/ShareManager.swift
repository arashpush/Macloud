import Foundation
import AppKit
import SwiftUI

enum FolderAccessStatus: Equatable {
    case notSelected
    case granted(itemCount: Int)
    case denied(String)
}

@MainActor
final class ShareManager: ObservableObject {
    @Published var shareName: String {
        didSet { UserDefaults.standard.set(shareName, forKey: "shareName") }
    }
    @Published var folderPath: String {
        didSet {
            UserDefaults.standard.set(folderPath, forKey: "folderPath")
            checkFolderAccess()
        }
    }
    @Published var ftpPortString: String {
        didSet { UserDefaults.standard.set(ftpPortString, forKey: "ftpPortString") }
    }
    @Published var portString: String {
        didSet { UserDefaults.standard.set(portString, forKey: "portString") }
    }
    @Published var requireAuth: Bool {
        didSet { UserDefaults.standard.set(requireAuth, forKey: "requireAuth") }
    }
    @Published var username: String {
        didSet { UserDefaults.standard.set(username, forKey: "username") }
    }
    @Published var password: String {
        didSet { UserDefaults.standard.set(password, forKey: "password") }
    }
    @Published var autoDiscoverDLNA: Bool {
        didSet { UserDefaults.standard.set(autoDiscoverDLNA, forKey: "autoDiscoverDLNA") }
    }
    @Published var preventSleep: Bool {
        didSet { UserDefaults.standard.set(preventSleep, forKey: "preventSleep") }
    }
    
    @Published private(set) var isOnAir = false {
        didSet {
            NSApplication.shared.applicationIconImage = AppIconRenderer.renderDockIcon(isOnAir: isOnAir)
        }
    }
    @Published private(set) var folderAccess: FolderAccessStatus = .notSelected
    @Published private(set) var interfaces: [NetworkUtils.InterfaceAddress] = []
    @Published private(set) var activeConnections = 0
    @Published private(set) var bytesServed: Int64 = 0
    @Published private(set) var recentLogs: [ServerLogEntry] = []
    @Published var errorMessage: String?
    
    private var httpServer: MediaServer?
    private var ftpServer: FTPServer?
    private var ssdpResponder: SSDPResponder?
    private var sleepActivity: NSObjectProtocol?
    private var ftpConnections = 0
    private var httpConnections = 0
    
    init() {
        let defaults = UserDefaults.standard
        self.shareName = defaults.string(forKey: "shareName") ?? "Macloud Media"
        self.folderPath = defaults.string(forKey: "folderPath") ?? ""
        self.ftpPortString = defaults.string(forKey: "ftpPortString") ?? "2121"
        self.portString = defaults.string(forKey: "portString") ?? "8080"
        if defaults.object(forKey: "requireAuth") != nil {
            self.requireAuth = defaults.bool(forKey: "requireAuth")
        } else {
            self.requireAuth = true
        }
        self.username = defaults.string(forKey: "username") ?? "tv"
        self.password = defaults.string(forKey: "password") ?? Self.generatePin()
        if defaults.object(forKey: "autoDiscoverDLNA") != nil {
            self.autoDiscoverDLNA = defaults.bool(forKey: "autoDiscoverDLNA")
        } else {
            self.autoDiscoverDLNA = true
        }
        if defaults.object(forKey: "preventSleep") != nil {
            self.preventSleep = defaults.bool(forKey: "preventSleep")
        } else {
            self.preventSleep = true
        }
        
        refreshNetwork()
        checkFolderAccess()
    }
    
    var primaryIP: String {
        interfaces.first?.ip ?? "127.0.0.1"
    }
    
    var ftpPort: UInt16 {
        UInt16(ftpPortString.trimmingCharacters(in: .whitespaces)) ?? 2121
    }
    
    var port: UInt16 {
        UInt16(portString.trimmingCharacters(in: .whitespaces)) ?? 8080
    }
    
    var ftpURL: String {
        "ftp://\(primaryIP):\(ftpPort)"
    }
    
    var httpURL: String {
        "http://\(primaryIP):\(port)"
    }
    
    var canGoOnAir: Bool {
        guard case .granted = folderAccess else { return false }
        guard UInt16(ftpPortString.trimmingCharacters(in: .whitespaces)) != nil else { return false }
        guard UInt16(portString.trimmingCharacters(in: .whitespaces)) != nil else { return false }
        if requireAuth {
            return !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
        }
        return true
    }
    
    func refreshNetwork() {
        interfaces = NetworkUtils.localIPv4Addresses()
    }
    
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder to Share"
        panel.message = "Select the folder you want to access from Android TV / VLC."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = url.path
        }
    }
    
    func checkFolderAccess() {
        guard !folderPath.isEmpty else {
            folderAccess = .notSelected
            return
        }
        
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folderPath, isDirectory: &isDir), isDir.boolValue else {
            folderAccess = .denied("Folder does not exist.")
            return
        }
        
        do {
            let items = try fm.contentsOfDirectory(atPath: folderPath)
            let visibleCount = items.filter { !$0.hasPrefix(".") }.count
            folderAccess = .granted(itemCount: visibleCount)
        } catch {
            folderAccess = .denied(error.localizedDescription)
        }
    }
    
    func generateNewPassword() {
        password = Self.generatePin()
    }
    
    private static func generatePin() -> String {
        String(format: "%06d", Int.random(in: 100000...999999))
    }
    
    func toggleOnAir() {
        if isOnAir {
            stopServer()
        } else {
            startServer()
        }
    }
    
    func startServer() {
        errorMessage = nil
        checkFolderAccess()
        refreshNetwork()
        
        guard canGoOnAir else {
            errorMessage = "Please complete folder access and valid settings before going On Air."
            return
        }
        
        let cleanName = shareName.trimmingCharacters(in: .whitespaces).isEmpty ? "Macloud" : shareName
        let rootURL = URL(fileURLWithPath: folderPath)
        let cleanUser = username.trimmingCharacters(in: .whitespaces)
        
        let ssdp = SSDPResponder(shareName: cleanName, httpPort: port)
        
        let httpConfig = MediaServer.Configuration(
            rootURL: rootURL,
            shareName: cleanName,
            port: port,
            requireAuth: requireAuth,
            username: cleanUser,
            password: password,
            dlnaEnabled: autoDiscoverDLNA,
            dlnaUDN: ssdp.deviceUDN
        )
        
        let ftpConfig = FTPServer.Configuration(
            rootURL: rootURL,
            shareName: cleanName,
            port: ftpPort,
            requireAuth: requireAuth,
            username: cleanUser,
            password: password
        )
        
        let newHTTP = MediaServer(configuration: httpConfig)
        newHTTP.onConnectionCountChange = { [weak self] count in
            Task { @MainActor in
                guard let self else { return }
                self.httpConnections = count
                self.activeConnections = self.httpConnections + self.ftpConnections
            }
        }
        newHTTP.onBytesServed = { [weak self] delta in
            Task { @MainActor in self?.bytesServed += delta }
        }
        newHTTP.onLog = { [weak self] entry in
            Task { @MainActor in self?.appendLog(entry) }
        }
        
        let newFTP = FTPServer(configuration: ftpConfig)
        newFTP.onStateChange = { [weak self] running, error in
            Task { @MainActor in
                guard let self else { return }
                self.isOnAir = running
                if let error {
                    self.errorMessage = error
                    self.stopServer()
                }
            }
        }
        newFTP.onConnectionCountChange = { [weak self] count in
            Task { @MainActor in
                guard let self else { return }
                self.ftpConnections = count
                self.activeConnections = self.httpConnections + self.ftpConnections
            }
        }
        newFTP.onBytesServed = { [weak self] delta in
            Task { @MainActor in self?.bytesServed += delta }
        }
        newFTP.onLog = { [weak self] entry in
            Task { @MainActor in self?.appendLog(entry) }
        }
        
        do {
            try newHTTP.start()
            try newFTP.start()
            self.httpServer = newHTTP
            self.ftpServer = newFTP
            if autoDiscoverDLNA {
                ssdp.start()
                self.ssdpResponder = ssdp
            }
            if preventSleep {
                acquireSleepAssertion()
            }
        } catch {
            newHTTP.stop()
            newFTP.stop()
            self.errorMessage = "Failed to start server: \(error.localizedDescription)"
            self.isOnAir = false
        }
    }
    
    func stopServer() {
        ssdpResponder?.stop()
        ssdpResponder = nil
        ftpServer?.stop()
        ftpServer = nil
        httpServer?.stop()
        httpServer = nil
        isOnAir = false
        ftpConnections = 0
        httpConnections = 0
        activeConnections = 0
        releaseSleepAssertion()
    }
    
    private func appendLog(_ entry: ServerLogEntry) {
        recentLogs.insert(entry, at: 0)
        if recentLogs.count > 40 {
            recentLogs.removeLast(recentLogs.count - 40)
        }
    }
    
    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }
    
    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
    
    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    
    private func acquireSleepAssertion() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
            reason: "Macloud is On Air sharing media"
        )
    }
    
    private func releaseSleepAssertion() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }
}
