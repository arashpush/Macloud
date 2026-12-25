import SwiftUI
import AppKit

@main
struct MacloudApp: App {
    @StateObject private var manager = ShareManager()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    
    var body: some Scene {
        WindowGroup("Macloud") {
            ContentView(manager: manager)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Macloud") {
                    openWindow(id: "about")
                }
            }
        }
        
        Window("About Macloud", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text(manager.isOnAir ? "On Air • \(manager.httpURL)" : "Macloud is Offline")
                    .font(.headline)
                Divider()
                Button(manager.isOnAir ? "Stop On Air" : "Go On Air") {
                    manager.toggleOnAir()
                }
                .disabled(!manager.isOnAir && !manager.canGoOnAir)
                
                if manager.isOnAir {
                    Button("Copy URL (\(manager.httpURL))") {
                        manager.copyToClipboard(manager.httpURL)
                    }
                }
                Divider()
                Button("Show Window") {
                    NSApp.activate(ignoringOtherApps: true)
                    if let window = NSApp.windows.first {
                        window.makeKeyAndOrderFront(nil)
                    }
                }
                Button("About Macloud") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "about")
                }
                Button("Quit Macloud") {
                    manager.stopServer()
                    NSApp.terminate(nil)
                }
            }
        } label: {
            Image(systemName: manager.isOnAir ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .symbolRenderingMode(.palette)
                .foregroundStyle(manager.isOnAir ? Color.green : Color.primary)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
