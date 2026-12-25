import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    private let repoURL = URL(string: "https://github.com/arashpush/Macloud")!
    private let profileURL = URL(string: "https://github.com/arashpush")!
    
    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: AppIconRenderer.renderDockIcon(isOnAir: false))
                .resizable()
                .frame(width: 84, height: 84)
                .shadow(color: .blue.opacity(0.25), radius: 10, y: 4)
            
            VStack(spacing: 4) {
                Text("Macloud")
                    .font(.title.bold())
                Text("Version \(version)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            
            Text("Simple native macOS media folder sharing for Android TV & VLC over FTP, DLNA, and HTTP.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            
            Divider().opacity(0.4)
            
            VStack(spacing: 8) {
                HStack {
                    Text("Developer")
                        .foregroundColor(.secondary)
                    Spacer()
                    Link("Arash (@arashpush)", destination: profileURL)
                        .fontWeight(.medium)
                }
                
                HStack {
                    Text("GitHub")
                        .foregroundColor(.secondary)
                    Spacer()
                    Link("github.com/arashpush/Macloud", destination: repoURL)
                        .fontWeight(.medium)
                }
                
                HStack {
                    Text("License")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("MIT Open Source")
                        .foregroundColor(.primary)
                }
            }
            .font(.subheadline)
            .padding(14)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            
            HStack(spacing: 12) {
                Link(destination: repoURL) {
                    Label("View on GitHub", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 380)
    }
}
