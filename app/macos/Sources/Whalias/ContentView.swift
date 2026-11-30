import AppKit
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            notices
            stage
        }
        .frame(minWidth: 560, minHeight: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(WhaliasAccent.color(for: colorScheme))
        .toolbar { toolbar }
        .background(WindowHider())
        .task { await refreshLoop() }
        .onReceive(NotificationCenter.default.publisher(for: .whaliasOpenWindow)) { _ in
            openWindow(id: "main")
        }
        .onChange(of: model.booting) { _, booting in
            if !booting {
                selectLocalFolderForFirstLaunch()
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if model.booting {
            EmptyView()
        } else if !installing, !model.error.isEmpty, !isBuildLog(model.error) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(model.error)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.installed, !replacesList, model.attention == .lookupsMissing {
                    Button("Repair") { Task { await model.repair() } }
                        .disabled(model.busy)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05))
        }
        if !model.booting, !installing, isBuildLog(model.error), !replacesList {
            VStack(alignment: .leading, spacing: 8) {
                Text("The command did not finish.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                BuildDetails(log: model.error)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05))
        }
        if !model.booting, !model.status.isEmpty {
            Text(model.status)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.primary.opacity(0.05))
        }
        if !model.booting, model.installed, model.otherInstalledCopy != nil {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("This copy is not the installed one. Repair points the tunnel at this copy.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Repair") { Task { await model.repair() } }
                    .disabled(model.busy)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05))
        }
    }

    @ViewBuilder
    private var stage: some View {
        if model.booting {
            splash
        } else if installing {
            installingView
        } else if !model.installed {
            SetupView(model: model)
        } else if model.attention == .checking {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if replacesList {
            BlockedList(model: model)
        } else if model.names.isEmpty {
            emptyNames
        } else {
            NamesList(model: model)
        }
    }

    private var splash: some View {
        VStack(spacing: 20) {
            WhaleMark(side: 128)
            Text(model.bootStatus)
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var installingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("You can close this window, and Whalias stays in the menu bar.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var emptyNames: some View {
        Group {
            if model.listProblem.isEmpty {
                Text("No names yet")
                    .font(.title3)
            } else {
                Text(model.listProblem)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.secondary)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var installing: Bool {
        model.busy && !model.installed
    }

    private var replacesList: Bool {
        switch model.attention {
        case .dockerMissing, .dockerDown, .controllerDown, .tunnelDown:
            true
        case .notInstalled, .checking, .lookupsMissing, .ready:
            false
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.booting {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 0, height: 0)
            }
        } else {
            ToolbarItem(placement: .navigation) {
                WhaleMark()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup(placement: .primaryAction) {
                StatusPill(model: model)
                Button("Settings") {
                    showWhaliasInDock()
                    openSettings()
                }
                if model.installed {
                    ControllerMenu(model: model)
                }
            }
        }
    }

    private func selectLocalFolderForFirstLaunch() {
        guard !model.installed, ReleaseImage.isPlaceholder, model.imageSource != "local" else { return }
        model.imageSource = "local"
    }

    private func refreshLoop() async {
        await model.bringUpOnLaunch()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            if !model.busy && !model.booting {
                await model.refresh()
            }
        }
    }
}

private struct SetupView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ImageSourceChoices(model: model)
                    dockerNote
                } header: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Whalias is not installed yet")
                            .font(.title2)
                            .foregroundStyle(.primary)
                        Text("One administrator password covers the helper, the controller, the public certificate, and the whalias command. The window stays yours.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("Install") { Task { await model.install() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!installAllowed)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var dockerNote: some View {
        if model.attention == .checking {
            Text("Checking Docker…")
                .foregroundStyle(.secondary)
        }
        if model.attention == .dockerDown {
            Text("Start Docker Desktop or OrbStack.")
        }
        if model.attention == .dockerMissing {
            Text("The Docker client was not found.")
        }
    }

    private var installAllowed: Bool {
        guard !model.busy, model.engineUp else { return false }
        if model.imageSource == "dockerhub" {
            return !ReleaseImage.isPlaceholder
        }
        return validateLocalDirectory(model.localDir)
    }
}

private struct BlockedList: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text(sentence)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if isBuildLog(model.error) {
                        BuildDetails(log: model.error)
                    }
                } header: {
                    Text(title)
                        .font(.title2)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8)
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showsAction {
                Divider()
                HStack {
                    Spacer()
                    actionButton
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        switch model.attention {
        case .dockerDown:
            "Docker is not running."
        case .dockerMissing:
            "Docker was not found."
        case .controllerDown:
            switch model.controllerState {
            case "missing":
                "The controller is missing."
            case "unlabeled":
                "The controller name is taken."
            default:
                "The controller is not running."
            }
        case .tunnelDown:
            "The tunnel is down."
        case .notInstalled, .checking, .lookupsMissing, .ready:
            ""
        }
    }

    private var sentence: String {
        switch model.attention {
        case .dockerDown:
            "Start Docker Desktop or OrbStack."
        case .dockerMissing:
            "The Docker client was not found."
        case .controllerDown:
            switch model.controllerState {
            case "missing":
                "Repair creates the missing controller."
            case "unlabeled":
                "Another container is named whalias, so rename or remove it."
            default:
                "Start the controller."
            }
        case .tunnelDown:
            "Names stay offline until the tunnel is running."
        case .notInstalled, .checking, .lookupsMissing, .ready:
            ""
        }
    }

    private var showsAction: Bool {
        switch model.attention {
        case .tunnelDown:
            true
        case .controllerDown:
            model.controllerState != "unlabeled"
        default:
            false
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch model.attention {
        case .tunnelDown:
            Button("Restart tunnel") { Task { await model.restartTunnel() } }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy)
        case .controllerDown:
            switch model.controllerState {
            case "missing":
                Button("Repair") { Task { await model.repair() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            case "unlabeled":
                EmptyView()
            default:
                Button("Start") { Task { await model.controller("start") } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || !model.engineUp)
            }
        default:
            EmptyView()
        }
    }
}

private struct BuildDetails: View {
    var log: String

    var body: some View {
        DisclosureGroup("Build details") {
            ScrollView {
                Text(log)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
        }
    }
}

/// A Docker build transcript is many lines. A cancelled password is one sentence.
private func isBuildLog(_ text: String) -> Bool {
    let lines = text.split(whereSeparator: \.isNewline)
    return lines.count >= 4 || text.count > 500
}

struct WindowHider: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            attach(view, context.coordinator)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            attach(view, context.coordinator)
        }
    }

    private func attach(_ view: NSView, _ coordinator: Coordinator) {
        guard let window = view.window else { return }
        window.isReleasedWhenClosed = false
        if window.delegate !== coordinator {
            window.delegate = coordinator
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            sender.orderOut(nil)
            MainActor.assumeIsolated {
                refreshWhaliasDockVisibility(ignoring: sender)
            }
            return false
        }
    }
}

struct MenuCommands: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(model.statusPhrase)
        if !openableNames.isEmpty {
            Divider()
            ForEach(openableNames) { row in
                Button(row.name.name) { model.openLink(row.url) }
            }
        }
        Divider()
        Button("Open Whalias") { showMainWindow() }
        Button("Settings…") {
            showWhaliasInDock()
            openSettings()
        }
        Divider()
        Button("Shutdown Whalias") { confirmShutdownWhalias() }
    }

    private var openableNames: [OpenableName] {
        let rows = model.names.compactMap { name -> OpenableName? in
            guard let url = openURL(name: name.name, url: name.url, certificate: name.certificate) else { return nil }
            return OpenableName(name: name, url: url)
        }
        let running = rows.filter { $0.name.running }
        let stopped = rows.filter { !$0.name.running }
        return Array((running + stopped).prefix(5))
    }
}

private struct OpenableName: Identifiable {
    var name: ListedName
    var url: String
    var id: String { name.id }
}

enum MenuBarIconPreference {
    /// Absent means the menu-bar whale is a template. Nothing writes false on first launch.
    static let fullColorKey = "showMenuBarIconInFullColor"
}

struct MenuBarLabel: View {
    @AppStorage(MenuBarIconPreference.fullColorKey) private var showFullColor = false

    var body: some View {
        if let image = menuBarStatusImage(fullColor: showFullColor) {
            Image(nsImage: image)
                .renderingMode(showFullColor ? .original : .template)
        } else {
            Image(systemName: "wave.3.right")
        }
    }
}

/// MenuBar.png is 72 pixels. AppKit treats that as 72 points, and the status
/// item uses that point size, so the whale dwarfs the other menu-bar icons.
/// Eighteen points is the menu-bar slot. This copy is the status image only.
/// The toolbar loads MenuBar.png itself and stays full color.
private func menuBarStatusImage(fullColor: Bool) -> NSImage? {
    guard let url = Bundle.main.url(forResource: "MenuBar", withExtension: "png"),
          let loaded = NSImage(contentsOf: url),
          let image = loaded.copy() as? NSImage else { return nil }
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = !fullColor
    return image
}
