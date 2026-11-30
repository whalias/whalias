import AppKit
import SwiftUI

@main
struct WhaliasApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Whalias", id: "main") {
            ContentView(model: AppModel.shared)
        }
        .defaultSize(width: 640, height: 560)
        .defaultLaunchBehavior(.presented)

        Settings {
            SettingsView(model: AppModel.shared)
        }

        MenuBarExtra {
            MenuCommands(model: AppModel.shared)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Set only for Shutdown, and for the root-user launch that must still exit.
@MainActor
enum WhaliasExit {
    static var allow = false
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
        if geteuid() == 0 {
            let alert = NSAlert()
            alert.messageText = "Open Whalias as the logged-in user."
            alert.informativeText = "Setup asks for an administrator password. macOS then asks again to trust the Whalias certificate. The window does not stay root."
            alert.runModal()
            MainActor.assumeIsolated {
                WhaliasExit.allow = true
            }
            NSApp.terminate(nil)
            return
        }
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.regular)
            WhaliasLoginItem.registerIfNeverChosen()
        }
    }

    /// Dock Quit and Command-Q share this path. Both leave the menu bar item running.
    /// A Mac logout, restart, or shut down is allowed through, without removing
    /// the controller container. Shutdown Whalias is the path that removes it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if WhaliasExit.allow || systemIsEndingTheSession() {
                return .terminateNow
            }
            for window in NSApp.windows where window.isVisible && window.level == .normal {
                window.orderOut(nil)
            }
            NSApp.setActivationPolicy(.accessory)
            return .terminateCancel
        }
    }

    /// Closing the window hides it. The Dock icon leaves with the window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            refreshWhaliasDockVisibility()
        }
    }

}

/// The Dock icon is shown only while a normal Whalias window is on screen.
@MainActor
func refreshWhaliasDockVisibility(ignoring closed: NSWindow? = nil) {
    let visible = NSApp.windows.contains { window in
        window !== closed && window.isVisible && window.level == .normal
    }
    NSApp.setActivationPolicy(visible ? .regular : .accessory)
}

@MainActor
func showWhaliasInDock() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
}

/// macOS puts a quit reason on the Apple Event when the person is logging out,
/// restarting, or shutting the Mac down. Dock Quit and Command-Q have no reason.
private func systemIsEndingTheSession() -> Bool {
    guard let event = NSAppleEventManager.shared().currentAppleEvent,
          let why = event.attributeDescriptor(forKeyword: AEKeyword(0x7768793F)) else {
        return false
    }
    switch why.enumCodeValue {
    case 0x6C6F676F, 0x726C676F, 0x72657374, 0x73687574:
        return true
    default:
        return false
    }
}
