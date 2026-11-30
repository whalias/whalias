import AppKit
import SwiftUI

struct NameGroup: Identifiable {
    var container: String
    var names: [ListedName]
    var id: String { container }
}

struct NamesList: View {
    @Bindable var model: AppModel
    /// Copy-flash start, keyed by ListedName.id, so a list refresh does not clear it.
    @State private var copiedAt: [String: ContinuousClock.Instant] = [:]

    private let columns = [
        GridItem(.flexible(minimum: 0), spacing: 16, alignment: .leading),
        GridItem(.flexible(minimum: 0), alignment: .leading),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(groups) { group in
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                        ForEach(group.names) { name in
                            NameCell(model: model, name: name, copiedAt: $copiedAt)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var groups: [NameGroup] {
        var order: [String] = []
        var buckets: [String: [ListedName]] = [:]
        for name in model.names {
            if buckets[name.container] == nil {
                order.append(name.container)
                buckets[name.container] = []
            }
            buckets[name.container, default: []].append(name)
        }
        return order.map { NameGroup(container: $0, names: buckets[$0] ?? []) }
    }
}

/// Monotonic, so a wall-clock change cannot stretch or cut short a copy flash.
private func secondsSince(_ instant: ContinuousClock.Instant) -> TimeInterval {
    let parts = instant.duration(to: .now).components
    return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
}

private struct NameCell: View {
    @Bindable var model: AppModel
    var name: ListedName
    @Binding var copiedAt: [String: ContinuousClock.Instant]
    @State private var animating: Bool

    private var systemLink: Color { Color(nsColor: .linkColor) }
    private var started: ContinuousClock.Instant? { copiedAt[name.id] }

    init(model: AppModel, name: ListedName, copiedAt: Binding<[String: ContinuousClock.Instant]>) {
        _model = Bindable(model)
        self.name = name
        _copiedAt = copiedAt
        let started = copiedAt.wrappedValue[name.id]
        let active = started.map { secondsSince($0) < 5 } ?? false
        _animating = State(initialValue: active)
    }

    var body: some View {
        TimelineView(.animation(paused: !animating)) { _ in
            let elapsed = started.map(secondsSince) ?? .infinity
            row(elapsed: elapsed)
                .onChange(of: elapsed >= 5) { _, finished in
                    if finished {
                        animating = false
                    }
                }
        }
        .onAppear(perform: syncAnimation)
        .onChange(of: started) { _, _ in
            syncAnimation()
        }
    }

    private func syncAnimation() {
        guard let started else {
            animating = false
            return
        }
        animating = secondsSince(started) < 5
    }

    private func copyName() {
        guard isValidListedName(name.name) else { return }
        model.copy(name.name)
        copiedAt[name.id] = .now
    }

    /// Ease-out from full light blue to nothing, reaching nothing at 3 seconds.
    private func highlightStrength(_ elapsed: TimeInterval) -> Double {
        guard elapsed < 3 else { return 0 }
        let remaining = 1 - max(0, elapsed) / 3
        return remaining * remaining
    }

    @ViewBuilder
    private func row(elapsed: TimeInterval) -> some View {
        let showCopied = elapsed.isFinite && elapsed < 5
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button(action: copyName) {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy")
                .pointerStyle(.default)
                .fixedSize()
                nameControl
            }
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .systemBlue).opacity(0.24 * highlightStrength(elapsed)))
                    .padding(.horizontal, -3)
                    .padding(.vertical, -2)
            }
            if showCopied {
                Text("Copied!")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .transition(.identity)
            }
            Spacer(minLength: 0)
        }
        .animation(nil, value: showCopied)
    }

    @ViewBuilder
    private var nameControl: some View {
        if let url = openURL(name: name.name, url: name.url, certificate: name.certificate) {
            Button {
                model.openLink(url)
            } label: {
                Text(name.name)
                    .font(.body)
                    .foregroundStyle(systemLink)
                    .underline(true, color: systemLink)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
        } else {
            NameTitle(name: name.name)
                .pointerStyle(.default)
        }
    }
}

struct NameTitle: View {
    var name: String

    private static let suffix = ".wha.internal"

    var body: some View {
        if name.hasSuffix(Self.suffix), name.count > Self.suffix.count {
            Text("\(Text(String(name.dropLast(Self.suffix.count))))\(Text(Self.suffix).foregroundStyle(.secondary))")
                .font(.body)
                .lineLimit(1)
        } else {
            Text(name)
                .font(.body)
                .lineLimit(1)
        }
    }
}
