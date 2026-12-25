import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var manager: ShareManager
    @State private var showPassword = false
    @State private var copiedField: String?
    @State private var isDropTargeted = false
    @State private var showActivity = false
    @State private var glowPulse = false
    @State private var showAbout = false
    
    private let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    
    var body: some View {
        ZStack {
            ambientBackdrop
            
            VStack(spacing: 16) {
                heroBar
                
                if let error = manager.errorMessage {
                    errorBanner(error)
                }
                
                HStack(alignment: .top, spacing: 16) {
                    // Left: Setup
                    VStack(spacing: 14) {
                        folderCard
                        settingsCard
                        readinessStrip
                    }
                    .frame(maxWidth: .infinity)
                    
                    // Right: Connect
                    VStack(spacing: 14) {
                        connectCard
                        activityDisclosure
                    }
                    .frame(maxWidth: .infinity)
                }
                
                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .frame(minWidth: 780, minHeight: 560)
        .sheet(isPresented: $showAbout) {
            AboutView()
        }
    }
    
    // MARK: - Ambient Backdrop for Liquid Glass
    private var ambientBackdrop: some View {
        ZStack {
            if manager.isOnAir {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.80, blue: 0.42).opacity(0.42),
                        Color(red: 0.25, green: 0.85, blue: 0.52).opacity(0.16),
                        Color.white.opacity(0.92)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Color(nsColor: .windowBackgroundColor)
                LinearGradient(
                    colors: [
                        Color.blue.opacity(0.08),
                        Color.cyan.opacity(0.04),
                        Color.clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .animation(.easeInOut(duration: 0.45), value: manager.isOnAir)
        .ignoresSafeArea()
    }
    
    // MARK: - Hero On Air Bar
    private var heroBar: some View {
        ZStack {
            if manager.isOnAir {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.green.opacity(glowPulse ? 0.42 : 0.24),
                                Color.green.opacity(0.08),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 10,
                            endRadius: 260
                        )
                    )
                    .blur(radius: 18)
                    .padding(-10)
            }
            
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill((manager.isOnAir ? Color.green : Color.blue).opacity(0.18))
                        .frame(width: 42, height: 42)
                    Image(systemName: manager.isOnAir ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(manager.isOnAir ? .green : .accentColor)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Macloud")
                            .font(.title2.bold())
                        statusPill
                    }
                    
                    if manager.isOnAir {
                        Text("\(manager.ftpURL)  •  \(manager.activeConnections) active  •  \(byteFormatter.string(fromByteCount: manager.bytesServed))")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Share any Mac folder to VLC on Android TV")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                
                Spacer()
                
                Button(action: { showAbout = true }) {
                    Image(systemName: "info.circle")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
                .help("About Macloud")
                
                onAirButton
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .liquidGlassCard(cornerRadius: 20, tint: manager.isOnAir ? .green.opacity(0.22) : nil)
            .shadow(color: manager.isOnAir ? Color.green.opacity(glowPulse ? 0.45 : 0.22) : .clear, radius: 16, y: 2)
        }
        .onChange(of: manager.isOnAir) { _, onAir in
            if onAir {
                withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                    glowPulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.3)) {
                    glowPulse = false
                }
            }
        }
    }
    
    @ViewBuilder
    private var onAirButton: some View {
        let label = HStack(spacing: 7) {
            Image(systemName: manager.isOnAir ? "dot.radiowaves.left.and.right" : "play.fill")
            Text(manager.isOnAir ? "On Air • Stop" : "Go On Air")
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        
        if #available(macOS 26.0, *) {
            Button(action: { manager.toggleOnAir() }) { label }
                .buttonStyle(.glassProminent)
                .tint(manager.isOnAir ? .green : .blue)
                .controlSize(.large)
                .disabled(!manager.isOnAir && !manager.canGoOnAir)
        } else {
            Button(action: { manager.toggleOnAir() }) { label }
                .buttonStyle(.borderedProminent)
                .tint(manager.isOnAir ? .green : .blue)
                .controlSize(.large)
                .disabled(!manager.isOnAir && !manager.canGoOnAir)
        }
    }
    
    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(manager.isOnAir ? Color.green : Color.secondary.opacity(0.6))
                .frame(width: 7, height: 7)
            Text(manager.isOnAir ? "ON AIR" : "OFFLINE")
                .font(.caption2.bold())
                .foregroundColor(manager.isOnAir ? .green : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((manager.isOnAir ? Color.green : Color.secondary).opacity(0.14))
        .clipShape(Capsule())
    }
    
    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.subheadline)
            Spacer()
            Button("Dismiss") { manager.errorMessage = nil }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 14, tint: .orange.opacity(0.15))
    }
    
    // MARK: - Folder Card
    private var folderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Shared Folder", systemImage: "folder.fill")
                    .font(.headline)
                Spacer()
                folderStatusBadge
            }
            
            HStack(spacing: 12) {
                Image(systemName: manager.folderPath.isEmpty ? "folder.badge.plus" : "folder.fill")
                    .font(.title2)
                    .foregroundColor(manager.folderPath.isEmpty ? .secondary : .accentColor)
                
                VStack(alignment: .leading, spacing: 2) {
                    if manager.folderPath.isEmpty {
                        Text("Drop a folder here or choose one")
                            .fontWeight(.medium)
                        Text("Movies, TV Shows, Music, or any directory")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(URL(fileURLWithPath: manager.folderPath).lastPathComponent)
                            .fontWeight(.semibold)
                        Text(manager.folderPath)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                
                Spacer()
                
                glassSecondaryButton("Choose…") {
                    manager.chooseFolder()
                }
                .disabled(manager.isOnAir)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isDropTargeted ? 0.08 : 0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isDropTargeted ? Color.accentColor : Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: isDropTargeted ? [5] : []))
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                guard !manager.isOnAir, let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        Task { @MainActor in
                            manager.folderPath = url.path
                        }
                    }
                }
                return true
            }
            
            if case .denied(let reason) = manager.folderAccess {
                HStack {
                    Text(reason)
                        .font(.caption)
                        .foregroundColor(.red)
                    Spacer()
                    Button("Open Privacy Settings") {
                        manager.openPrivacySettings()
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                }
            }
        }
        .padding(16)
        .liquidGlassCard()
    }
    
    @ViewBuilder
    private var folderStatusBadge: some View {
        switch manager.folderAccess {
        case .notSelected:
            Text("Required")
                .font(.caption2.bold())
                .foregroundColor(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.14))
                .clipShape(Capsule())
        case .granted(let count):
            Text("\(count) items")
                .font(.caption2.bold())
                .foregroundColor(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.14))
                .clipShape(Capsule())
        case .denied:
            Text("No Access")
                .font(.caption2.bold())
                .foregroundColor(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.14))
                .clipShape(Capsule())
        }
    }
    
    // MARK: - Settings Card
    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Share & Security", systemImage: "lock.shield.fill")
                .font(.headline)
            
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Share Name")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("Macloud Media", text: $manager.shareName)
                        .textFieldStyle(.roundedBorder)
                        .disabled(manager.isOnAir)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("FTP Port")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("2121", text: $manager.ftpPortString)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 76)
                        .disabled(manager.isOnAir)
                }
            }
            
            Divider().opacity(0.4)
            
            Toggle("Require Username & Password (FTP)", isOn: $manager.requireAuth)
                .disabled(manager.isOnAir)
            
            if manager.requireAuth {
                HStack(spacing: 10) {
                    TextField("Username", text: $manager.username)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .disabled(manager.isOnAir)
                    
                    Group {
                        if showPassword {
                            TextField("Password", text: $manager.password)
                        } else {
                            SecureField("Password", text: $manager.password)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .disabled(manager.isOnAir)
                    
                    Button(action: { showPassword.toggle() }) {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(showPassword ? "Hide" : "Show")
                    
                    glassSecondaryButton("New PIN") {
                        manager.generateNewPassword()
                    }
                    .disabled(manager.isOnAir)
                }
            }
            
            Toggle("Auto-discover in VLC Local Network (DLNA)", isOn: $manager.autoDiscoverDLNA)
                .font(.subheadline)
                .disabled(manager.isOnAir)
            
            Toggle("Keep Mac awake while On Air", isOn: $manager.preventSleep)
                .font(.subheadline)
        }
        .padding(16)
        .liquidGlassCard()
    }
    
    // MARK: - Readiness Strip
    private var readinessStrip: some View {
        let folderOK: Bool = {
            if case .granted = manager.folderAccess { return true }
            return false
        }()
        let netOK = !manager.interfaces.isEmpty
        
        return HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: folderOK ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundColor(folderOK ? .green : .orange)
                Text("Folder")
                    .font(.caption)
            }
            
            HStack(spacing: 5) {
                Image(systemName: netOK ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundColor(netOK ? .green : .orange)
                Text(netOK ? "LAN: \(manager.primaryIP)" : "No LAN IP")
                    .font(.caption)
            }
            
            Spacer()
            
            Button("Permissions") {
                manager.openLocalNetworkSettings()
            }
            .font(.caption)
            .buttonStyle(.link)
            
            Button(action: {
                manager.checkFolderAccess()
                manager.refreshNetwork()
            }) {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Refresh status")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 14)
    }
    
    // MARK: - Connect Card
    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Connect on Android TV (VLC)", systemImage: "tv.fill")
                .font(.headline)
            
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    copyableRow(title: "Server IP (FTP)", value: manager.primaryIP, key: "ip")
                    copyableRow(title: "FTP Port", value: "\(manager.ftpPort)", key: "port")
                    copyableRow(title: "FTP Address", value: manager.ftpURL, key: "url")
                    if manager.requireAuth {
                        copyableRow(title: "FTP Login", value: "\(manager.username) / \(manager.password)", key: "creds")
                    }
                }
                
                QRCodeView(text: manager.ftpURL)
                    .frame(width: 108, height: 108)
            }
            
            Divider().opacity(0.4)
            
            VStack(alignment: .leading, spacing: 4) {
                if manager.autoDiscoverDLNA {
                    Text("• **Auto-Discover:** Open **VLC → Local Network** and look for **\(manager.shareName)**.")
                }
                Text("• **FTP (with Password):** **Add a server → FTP** → Server **\(manager.primaryIP)**, Port **\(manager.ftpPort)**\(manager.requireAuth ? ", User **\(manager.username)**" : "").")
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding(16)
        .liquidGlassCard()
    }
    
    private func copyableRow(title: String, value: String, key: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer()
            Button(action: {
                manager.copyToClipboard(value)
                copiedField = key
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    if copiedField == key { copiedField = nil }
                }
            }) {
                Image(systemName: copiedField == key ? "checkmark" : "doc.on.doc")
                    .font(.caption)
                    .foregroundColor(copiedField == key ? .green : .secondary)
            }
            .buttonStyle(.borderless)
            .help("Copy \(title)")
        }
    }
    
    // MARK: - Compact Activity Disclosure
    private var activityDisclosure: some View {
        DisclosureGroup(isExpanded: $showActivity) {
            if manager.recentLogs.isEmpty {
                Text(manager.isOnAir ? "Waiting for VLC or browser requests…" : "Go On Air to see activity.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(manager.recentLogs) { entry in
                            HStack(spacing: 8) {
                                Text("\(entry.statusCode)")
                                    .font(.caption2.monospaced().bold())
                                    .foregroundColor(entry.statusCode < 400 ? .green : .orange)
                                    .frame(width: 26, alignment: .leading)
                                Text(entry.method)
                                    .font(.caption.monospaced().bold())
                                    .frame(width: 64, alignment: .leading)
                                Text(entry.path)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(height: 90)
                .padding(.top, 6)
            }
        } label: {
            HStack {
                Label("Live Activity", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(manager.activeConnections) active")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 14)
    }
    
    @ViewBuilder
    private func glassSecondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        if #available(macOS 26.0, *) {
            Button(title, action: action)
                .buttonStyle(.glass)
                .controlSize(.small)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

private extension View {
    @ViewBuilder
    func liquidGlassCard(cornerRadius: CGFloat = 18, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else {
                self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
    }
}
