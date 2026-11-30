import SwiftUI

struct WhaleMark: View {
    var side: CGFloat = 20

    var body: some View {
        if let url = Bundle.main.url(forResource: "MenuBar", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .renderingMode(.original)
                .frame(width: side, height: side)
                .accessibilityLabel("Whalias")
        }
    }
}

struct StatusPill: View {
    @Bindable var model: AppModel
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.attention == .ready ? WhaliasAccent.dynamic : Color.secondary.opacity(0.55))
                    .frame(width: 8, height: 8)
                Text(model.statusPhrase)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status, \(model.statusPhrase)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            StatusPopover(model: model)
        }
    }
}

private struct StatusPopover: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("Docker", dockerDetail)
            row("Controller", model.controllerSummary)
            row("Tunnel", model.tunnelPhrase)
            row("Name lookups", model.lookupsPhrase)
            fix
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private var dockerDetail: String {
        if model.attention == .dockerDown {
            return "Start Docker Desktop or OrbStack."
        }
        return model.dockerSummary
    }

    @ViewBuilder
    private var fix: some View {
        switch model.attention {
        case .controllerDown:
            ControllerFix(model: model)
        case .tunnelDown:
            Button("Restart tunnel") { Task { await model.restartTunnel() } }
                .disabled(model.busy)
        case .lookupsMissing:
            Button("Repair") { Task { await model.repair() } }
                .disabled(model.busy)
        case .dockerDown, .dockerMissing, .notInstalled, .checking, .ready:
            EmptyView()
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Repair creates a missing controller. A container that only has the name
/// whalias is left alone, so it gets no button.
struct ControllerFix: View {
    @Bindable var model: AppModel

    var body: some View {
        switch model.controllerState {
        case "missing":
            Button("Repair") { Task { await model.repair() } }
                .disabled(model.busy)
        case "unlabeled":
            EmptyView()
        default:
            Button("Start") { Task { await model.controller("start") } }
                .disabled(model.busy || !model.engineUp)
        }
    }
}

struct ControllerMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Menu("Controller") {
            Button("Start") { Task { await model.controller("start") } }
            Button("Stop") { Task { await model.controller("stop") } }
            Button("Restart") { Task { await model.controller("restart") } }
            Divider()
            Button("Recreate") { Task { await model.recreate() } }
            if model.imageSource == "local" {
                Button("Rebuild") { Task { await model.rebuild() } }
            }
        }
        .disabled(model.busy || !model.engineUp)
    }
}
