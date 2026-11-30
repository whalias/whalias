import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmUninstall = false

    var body: some View {
        TabView {
            GeneralSettings(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            MaintenanceSettings(model: model, confirmUninstall: $confirmUninstall)
                .tabItem { Label("Maintenance", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 520, height: 500)
        .tint(WhaliasAccent.color(for: colorScheme))
        .confirmationDialog("Uninstall Whalias?", isPresented: $confirmUninstall) {
            Button("Uninstall", role: .destructive) {
                Task { await model.uninstall() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the tunnel, the CA trust, the command, and, when Docker answers, the whalias controller, bridge, and volume. Other containers stay.")
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var model: AppModel
    @AppStorage(MenuBarIconPreference.fullColorKey) private var showMenuBarIconInFullColor = false
    @State private var startAtLogin = true
    @State private var loginFailure = ""
    @State private var confirmShutdown = false

    var body: some View {
        Form {
            Section("Image") {
                ImageSourceChoices(model: model)
            }
            Section {
                Toggle("Hosts-file fallback", isOn: Binding(
                    get: { model.hostsFallback },
                    set: { want in Task { await model.setHostsFallback(want) } }
                ))
                .disabled(model.busy || !model.installed)
            } header: {
                Text("Hosts file")
            } footer: {
                Text(model.installed
                    ? "The fallback stays off until you turn it on. It writes only the lines between “# BEGIN Whalias” and “# END Whalias”."
                    : "The fallback is available after Whalias is installed.")
            }
            Section {
                Toggle("Start Whalias when you log in", isOn: Binding(
                    get: { startAtLogin },
                    set: { want in setStartAtLogin(want) }
                ))
                if startAtLogin && WhaliasLoginItem.needsApproval {
                    Text("The Mac still has to allow Whalias in System Settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !loginFailure.isEmpty {
                    Text(loginFailure)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Section {
                Toggle("Show menu bar icon as full color", isOn: $showMenuBarIconInFullColor)
            }
            Section {
                Button("Shutdown Whalias") { confirmShutdown = true }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            WhaliasLoginItem.registerIfNeverChosen()
            startAtLogin = WhaliasLoginItem.isOn
            loginFailure = WhaliasLoginItem.failure ?? ""
        }
        .confirmationDialog("Shutdown Whalias?", isPresented: $confirmShutdown) {
            Button("Shutdown Whalias") {
                Task { await shutdownWhaliasAndExit() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops and removes the Whalias controller container.")
        }
    }

    private func setStartAtLogin(_ want: Bool) {
        if want {
            switch WhaliasLoginItem.register() {
            case .on, .needsApproval:
                UserDefaults.standard.set(true, forKey: WhaliasLoginItem.choiceKey)
                startAtLogin = true
                loginFailure = ""
            case .failed(let message):
                startAtLogin = false
                loginFailure = message
            }
        } else {
            switch WhaliasLoginItem.unregister() {
            case .failed(let message):
                startAtLogin = true
                loginFailure = message
            case .on, .needsApproval:
                UserDefaults.standard.set(false, forKey: WhaliasLoginItem.choiceKey)
                startAtLogin = false
                loginFailure = ""
            }
        }
    }
}

struct ImageSourceChoices: View {
    @Bindable var model: AppModel

    private var hubAvailable: Bool { !ReleaseImage.isPlaceholder }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                model.imageSource = "dockerhub"
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: model.imageSource == "dockerhub" ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(hubMark)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Docker Hub")
                        Text(hubAvailable ? "Recommended for regular use. Downloads docker.io/whalias/whalias." : "Not available in this build yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!hubAvailable)
            .opacity(hubAvailable ? 1 : 0.45)
            .accessibilityElement(children: .combine)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button {
                    model.imageSource = "local"
                } label: {
                    Image(systemName: model.imageSource == "local" ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(model.imageSource == "local" ? WhaliasAccent.dynamic : Color.secondary)
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        model.imageSource = "local"
                    } label: {
                        Text("A folder on this Mac")
                    }
                    .buttonStyle(.plain)
                    Text("For development of a Whalias image built on this Mac. Not normally needed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if !model.localDir.isEmpty {
                        folderLine
                    }
                    Button("Choose…") { chooseWhaliasFolder(model) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var hubMark: Color {
        guard hubAvailable else { return Color.secondary }
        return model.imageSource == "dockerhub" ? WhaliasAccent.dynamic : Color.secondary
    }

    @ViewBuilder
    private var folderLine: some View {
        if model.localDir.isEmpty {
            Text("Choose a folder that contains a Dockerfile.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if validateLocalDirectory(model.localDir) {
            Text("Ready to build from \(folderName).")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if model.localDir.contains(" ") || model.localDir.contains("=") {
            Text("Choose a folder whose path has no spaces.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Text("Choose a folder that contains a Dockerfile.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var folderName: String {
        URL(fileURLWithPath: model.localDir).lastPathComponent
    }
}

@MainActor
func chooseWhaliasFolder(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = false
    panel.prompt = "Choose"
    panel.message = "Choose the folder that contains the Dockerfile."
    if panel.runModal() == .OK, let url = panel.url {
        model.localDir = url.path
        model.imageSource = "local"
    }
}

private struct MaintenanceSettings: View {
    @Bindable var model: AppModel
    @Binding var confirmUninstall: Bool

    var body: some View {
        Form {
            Section {
                Button("Repair") { Task { await model.repair() } }
                Button("Restart tunnel") { Task { await model.restartTunnel() } }
                Button("Trust CA") { Task { await model.trustCA() } }
                Button("Remove CA trust") { Task { await model.untrustCA() } }
            } footer: {
                if !model.installed {
                    Text("Maintenance is available after Whalias is installed.")
                }
            }
            .disabled(model.busy || !model.installed)
            Section {
                DisclosureGroup("Technical details") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Socket")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(model.socket.isEmpty ? "No socket path recorded." : model.socket)
                            .textSelection(.enabled)
                        Text(model.tunnelSummary)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let other = model.otherInstalledCopy {
                            Text("The tunnel checks \(other).")
                                .textSelection(.enabled)
                        }
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                }
            }
            Section {
                Button("Uninstall") { confirmUninstall = true }
                    .disabled(model.busy || !model.installed)
            }
        }
        .formStyle(.grouped)
    }
}
