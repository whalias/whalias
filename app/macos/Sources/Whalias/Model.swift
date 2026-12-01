import AppKit
import Foundation
import Observation

extension Notification.Name {
    static let whaliasOpenWindow = Notification.Name("whaliasOpenWindow")
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var dockerSummary = "Checking Docker…"
    var controllerSummary = "Checking the controller…"
    var tunnelSummary = "Checking the tunnel…"
    var resolverSummary = ""
    var names: [ListedName] = []
    var hostsFallback = false
    var imageSource = "dockerhub"
    var localDir = ""
    var installed = false
    var dockerBinary: String?
    var engineUp = false
    var socket = ""
    var busy = false
    var booting = true
    var bootStatus = "Loading config..."
    var status = ""
    var error = ""
    /// The controller list's own complaint, kept apart from `status` so the window can show it without dumping status.
    var listProblem = ""
    private var loadedConfig = false
    private var repairTried = false
    private var controllerRunning = false
    /// The controller's `docker inspect` state, or "missing" or "unlabeled".
    private(set) var controllerState = ""

    func refresh() async {
        let snapshot = await Task.detached(priority: .userInitiated) {
            inspectDocker()
        }.value
        let tunnel = await Task.detached(priority: .userInitiated) {
            describeTunnel()
        }.value
        dockerBinary = snapshot.binary
        engineUp = snapshot.engineUp
        socket = snapshot.socket
        names = snapshot.names
        if snapshot.binary == nil {
            dockerSummary = "Docker client was not found."
        } else if !snapshot.engineUp {
            dockerSummary = "Docker is not running."
        } else {
            let context = snapshot.context.isEmpty ? "current context" : snapshot.context
            dockerSummary = "Docker is running (\(context))."
        }
        controllerRunning = snapshot.controller == "running"
        controllerState = snapshot.controller
        switch snapshot.controller {
        case "running":
            controllerSummary = "Controller whalias is running."
        case "missing":
            controllerSummary = "Controller whalias is missing."
        case "unlabeled":
            controllerSummary = "Container whalias is missing the dev.whalias.role=controller label."
        default:
            controllerSummary = "Controller whalias is \(snapshot.controller)."
        }
        tunnelSummary = tunnel
        if let text = try? String(contentsOfFile: HostPaths.resolver, encoding: .utf8) {
            resolverSummary = text == HostPaths.resolverText ? "Resolver wha.internal is installed." : "Resolver wha.internal does not match the expected nameserver and port."
        } else {
            resolverSummary = "Resolver wha.internal is missing."
        }
        if let hosts = try? String(contentsOfFile: HostPaths.hosts, encoding: .utf8) {
            hostsFallback = hostsBlockIsOn(hosts)
        }
        if !loadedConfig, let config = try? String(contentsOfFile: HostPaths.config, encoding: .utf8) {
            let parsed = parseConfig(config)
            imageSource = parsed.source
            localDir = parsed.localDir
            loadedConfig = true
        }
        installed = FileManager.default.fileExists(atPath: HostPaths.config)
        listProblem = snapshot.listError
        if case .unrecordable(let reason) = appPathState() {
            error = reason
        }
    }

    func install() async {
        guard engineUp, dockerBinary != nil else {
            error = "Docker has to be running before Whalias can install."
            return
        }
        if imageSource == "dockerhub" && ReleaseImage.isPlaceholder {
            error = "The Docker Hub digest is a placeholder. This build will not pull it. Choose a local build, or wait until a release digest is set."
            return
        }
        if imageSource == "local" && !validateLocalDirectory(localDir) {
            error = "Choose a local clone that contains a Dockerfile."
            return
        }
        repairTried = true
        await runPrivileged("bootstrap", success: "Whalias is installed.")
        status = ""
        loadedConfig = false
        await refresh()
    }

    func repair() async {
        repairTried = true
        guard engineUp || !missingPieces(controllerRunning: controllerRunning).isEmpty || isOtherCopy else { return }
        await runPrivileged("repair", success: "Whalias repaired the missing pieces.")
        await refresh()
    }

    private var isOtherCopy: Bool {
        if case .otherCopy = appPathState() { return true }
        return false
    }

    func setHostsFallback(_ enable: Bool) async {
        if !enable {
            await runPrivileged("hosts-off", success: "The hosts-file fallback is off.")
            await refresh()
            return
        }
        let lines = names.compactMap { name -> String? in
            guard isStableAddress(name.address), isValidListedName(name.name) else { return nil }
            return name.address + " " + name.name
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("whalias-names-\(UUID().uuidString).txt")
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        } catch {
            self.error = error.localizedDescription
            return
        }
        defer { try? FileManager.default.removeItem(at: file) }
        await runPrivileged("hosts-on", extra: ["--names", file.path], success: "The hosts-file fallback is on.")
        await refresh()
    }

    func trustCA() async {
        await runPrivileged("trust-ca", success: "The public CA is trusted.")
        await refresh()
    }

    func untrustCA() async {
        await runPrivileged("untrust-ca", success: "The public CA trust was removed. The private key is still in the volume.")
        await refresh()
    }

    func restartTunnel() async {
        if installedHelperDiffers() || installedCommandDiffers() {
            await runPrivileged("repair", success: "The tunnel service was updated.")
            return
        }
        if await TunnelControl.send("ping") == "pong" {
            _ = await TunnelControl.send("restart")
            status = "The tunnel is restarting."
            await refresh()
            return
        }
        await runPrivileged("restart-tunnel", success: "The tunnel service was started.")
    }

    func uninstall() async {
        let bundled = Bundle.main.url(forResource: "whalias", withExtension: nil)?.path
        let executable: String
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled) {
            executable = bundled
        } else if FileManager.default.isExecutableFile(atPath: HostPaths.command) {
            executable = HostPaths.command
        } else {
            error = "The whalias command is not in this app."
            return
        }
        busy = true
        status = ""
        error = ""
        let result = await Task.detached(priority: .userInitiated) {
            runCommand(executable, ["uninstall"])
        }.value
        busy = false
        status = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status != 0 {
            let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            error = errText.isEmpty ? "Uninstall did not finish." : errText
        } else {
            switch WhaliasLoginItem.unregister() {
            case .failed(let message):
                error = "Whalias was removed, and Start at login could not be turned off. \(message)"
            case .on, .needsApproval:
                UserDefaults.standard.set(false, forKey: WhaliasLoginItem.choiceKey)
            }
        }
        loadedConfig = false
        repairTried = false
        await refresh()
    }

    func controller(_ action: String) async {
        guard let dockerBinary else { return }
        let binary = dockerBinary
        busy = true
        error = ""
        let label = await Task.detached(priority: .userInitiated) {
            runCommand(binary, ["container", "inspect", "--format", "{{index .Config.Labels \"dev.whalias.role\"}}", "whalias"])
        }.value
        guard label.status == 0, label.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "controller" else {
            busy = false
            if label.status == 0 {
                error = "A container named whalias exists without the dev.whalias.role=controller label. It was left unchanged."
            } else {
                error = label.stderr.isEmpty ? "Controller whalias could not be inspected." : label.stderr
            }
            return
        }
        let result = await Task.detached(priority: .userInitiated) {
            runCommand(binary, [action, "whalias"])
        }.value
        busy = false
        if result.status != 0 {
            error = result.stderr.isEmpty ? result.stdout : result.stderr
        }
        await refresh()
    }

    func rebuild() async {
        guard let dockerBinary else { return }
        guard imageSource == "local", validateLocalDirectory(localDir) else {
            error = "A local rebuild needs the clone that contains the Dockerfile."
            return
        }
        let directory = localDir
        let binary = dockerBinary
        busy = true
        let built = await Task.detached(priority: .userInitiated) {
            runCommand(binary, ["build", "-t", "whalias:local", directory])
        }.value
        busy = false
        guard built.status == 0 else {
            error = built.stderr.isEmpty ? "The local build failed." : built.stderr
            return
        }
        await recreate()
    }

    func recreate() async {
        guard let dockerBinary else { return }
        guard let image = controllerImage(source: imageSource) else {
            error = "The Docker Hub digest is a placeholder. Refusing to pull. Use a local build."
            return
        }
        let binary = dockerBinary
        let imageName = image
        let keys = keysMountPath()
        busy = true
        error = ""
        let label = await Task.detached(priority: .userInitiated) {
            runCommand(binary, ["container", "inspect", "--format", "{{index .Config.Labels \"dev.whalias.role\"}}", "whalias"])
        }.value
        var removeErr = ""
        if label.status == 0 {
            if label.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "controller" {
                busy = false
                error = "A container named whalias exists without the dev.whalias.role=controller label. It was left unchanged."
                return
            }
            let removed = await Task.detached(priority: .userInitiated) {
                runCommand(binary, ["rm", "-f", "whalias"])
            }.value
            removeErr = removed.stderr
        } else {
            let errLower = label.stderr.lowercased()
            if !errLower.contains("no such") && !errLower.contains("not found") {
                busy = false
                error = label.stderr.isEmpty ? "Controller whalias could not be inspected." : label.stderr
                return
            }
        }
        let created = await Task.detached(priority: .userInitiated) {
            runCommand(binary, dockerArguments(image: imageName, keysMount: keys))
        }.value
        busy = false
        if created.status != 0 {
            error = created.stderr.isEmpty ? removeErr : created.stderr
        }
        await refresh()
    }

    /// Stops and deletes the controller container. The image stays, and so does every other container.
    /// Returns true when Shutdown may exit the process.
    func removeControllerForShutdown() async -> Bool {
        let binary = dockerBinary ?? findDocker()
        guard let binary else {
            error = "Docker client was not found."
            return false
        }
        busy = true
        error = ""
        let label = await Task.detached(priority: .userInitiated) {
            runCommand(binary, ["container", "inspect", "--format", "{{index .Config.Labels \"dev.whalias.role\"}}", "whalias"])
        }.value
        if label.status == 0 {
            if label.stdout.trimmingCharacters(in: .whitespacesAndNewlines) != "controller" {
                busy = false
                error = "A container named whalias exists without the dev.whalias.role=controller label. It was left unchanged."
                return false
            }
            let removed = await Task.detached(priority: .userInitiated) {
                runCommand(binary, ["rm", "-f", "whalias"])
            }.value
            busy = false
            if removed.status != 0 {
                let errText = removed.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let outText = removed.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                error = errText.isEmpty ? (outText.isEmpty ? "The controller container was not removed." : outText) : errText
                return false
            }
            return true
        }
        let errLower = label.stderr.lowercased()
        if errLower.contains("no such") || errLower.contains("not found") {
            busy = false
            return true
        }
        busy = false
        error = label.stderr.isEmpty ? "Controller whalias could not be inspected." : label.stderr
        return false
    }

    func copy(_ name: String) {
        guard isValidListedName(name) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
        status = "Copied \(name)"
    }

    func openLink(_ url: String) {
        guard let value = URL(string: url),
              value.scheme == "https",
              let host = value.host,
              isValidListedName(host),
              url == "https://" + host else { return }
        NSWorkspace.shared.open(value)
    }

    private func runPrivileged(_ command: String, extra: [String] = [], success: String) async {
        guard !busy else { return }
        do {
            let socketArg = validateSocket(socket) ? socket : ""
            var shell = try privilegedCommand(command, source: imageSource, localDir: localDir, socket: socketArg)
            if !extra.isEmpty {
                shell += " " + extra.map(shellQuote).joined(separator: " ")
            }
            busy = true
            error = ""
            let command = shell
            _ = try await Task.detached(priority: .userInitiated) {
                try Privileged.run(command)
            }.value
            busy = false
            status = success
        } catch {
            busy = false
            self.error = error.localizedDescription
        }
    }

    func missingPieces(controllerRunning: Bool) -> [String] {
        var missing: [String] = []
        let files = FileManager.default
        if !files.isExecutableFile(atPath: HostPaths.helper) { missing.append("helper") }
        if !files.fileExists(atPath: HostPaths.plist) { missing.append("LaunchDaemon") }
        if !files.isExecutableFile(atPath: HostPaths.command) { missing.append("whalias command") }
        if !files.fileExists(atPath: HostPaths.dockerHost) { missing.append("Docker socket record") }
        // Remove CA trust leaves a marker; only Trust CA undoes that.
        if controllerRunning && !files.fileExists(atPath: HostPaths.ca) && !files.fileExists(atPath: HostPaths.caUntrusted) {
            missing.append("public CA")
        }
        if (try? String(contentsOfFile: HostPaths.resolver, encoding: .utf8)) != HostPaths.resolverText {
            missing.append("resolver")
        }
        if case .missing = appPathState() {
            missing.append("app path")
        }
        return missing
    }

    /// The first look starts Docker and the controller without an administrator
    /// password. The running tunnel service opens the WireGuard tunnel when
    /// asked. A password is used only when that service is missing, not
    /// answering, or older than this app. The splash stays up until the wait
    /// finishes. A problem that appears after this returns is left on screen.
    func bringUpOnLaunch() async {
        defer { booting = false }
        bootStatus = "Loading config..."
        await refresh()
        guard installed else { return }
        bootStatus = "Checking Docker..."
        if !engineUp, dockerBinary != nil {
            bootStatus = "Starting Docker..."
            openDockerEngine()
            for _ in 0..<20 {
                if engineUp { break }
                try? await Task.sleep(for: .seconds(1))
                await refresh()
            }
        }
        if controllerState == "unlabeled" { return }
        bootStatus = "Checking the controller..."
        if engineUp, controllerState != "running" {
            bootStatus = "Starting the controller..."
            if controllerState == "missing" {
                await recreate()
            } else {
                await controller("start")
            }
            await refresh()
        }
        if controllerState == "unlabeled" || !engineUp { return }
        switch appPathState() {
        case .otherCopy, .unrecordable:
            return
        case .current, .missing:
            break
        }
        bootStatus = "Checking the tunnel..."
        let hostMissing = !nameLookupsInstalled || !missingPieces(controllerRunning: controllerRunning).isEmpty
        if installedHelperDiffers() || installedCommandDiffers() || hostMissing {
            bootStatus = "Starting the tunnel service (may need admin auth)..."
            await repair()
        } else if await TunnelControl.send("ping") != "pong" {
            bootStatus = "Starting the tunnel service (may need admin auth)..."
            await runPrivileged("restart-tunnel", success: "The tunnel service was started.")
        }
        guard controllerState == "running" else { return }
        if !tunnelIsUp {
            bootStatus = "Starting the tunnel..."
            if await TunnelControl.send("ping") == "pong" {
                _ = await TunnelControl.send("start")
            }
            for _ in 0..<30 {
                if tunnelIsUp { break }
                try? await Task.sleep(for: .seconds(1))
                await refresh()
            }
        }
    }

    /// The installed helper is the one launchd runs. It differs until a repair
    /// copies the helper from this app. That helper stays running and opens the
    /// tunnel again after Shutdown removes the controller.
    private func installedHelperDiffers() -> Bool {
        guard let bundled = Bundle.main.url(forResource: "helper", withExtension: "sh") else {
            return false
        }
        guard let bundledData = try? Data(contentsOf: bundled),
              let installedData = try? Data(contentsOf: URL(fileURLWithPath: HostPaths.helper)) else {
            return true
        }
        return bundledData != installedData
    }

    /// Repair copies /usr/local/bin/whalias from the app. A newer app keeps
    /// the installed command until that copy happens.
    private func installedCommandDiffers() -> Bool {
        guard let bundled = Bundle.main.url(forResource: "whalias", withExtension: nil) else {
            return false
        }
        guard let bundledData = try? Data(contentsOf: bundled),
              let installedData = try? Data(contentsOf: URL(fileURLWithPath: HostPaths.command)) else {
            return true
        }
        return bundledData != installedData
    }

    private func openDockerEngine() {
        let hint = socket.lowercased()
        let name = hint.contains("orbstack") ? "OrbStack" : "Docker"
        let url = URL(fileURLWithPath: "/Applications/\(name).app")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.open(url)
    }

    enum AppPathState {
        case current
        case missing
        /// app.path names another Whalias.app that still exists. Repairing
        /// would move the tunnel to this copy, so that waits for the person.
        case otherCopy(String)
        /// This copy is somewhere the helper must not be pointed at.
        case unrecordable(String)
    }

    func appPathState() -> AppPathState {
        let here: String
        do {
            here = try recordableAppPath()
        } catch {
            return .unrecordable(error.localizedDescription)
        }
        guard let recorded = recordedAppPath() else { return .missing }
        if recorded == here { return .current }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: recorded, isDirectory: &isDirectory), isDirectory.boolValue {
            return .otherCopy(recorded)
        }
        return .missing
    }
}

func describeTunnel() -> String {
    let job = runCommand("/bin/launchctl", ["print", "system/dev.whalias.tunnel"])
    // Ask for the network route. `route -n get 10.254.253.1` returns a cloned
    // host route, with destination 10.254.253.1 and no mask, once that address
    // has been used. That clone is not the 10.254.253.0/24 route.
    let route = runCommand("/sbin/route", ["-n", "get", "-net", "10.254.253.0/24"])
    let loaded = job.status == 0
    let running = loaded && job.stdout.contains("state = running")
    let routed = stableRouteInterface(route.stdout) != nil
    if running && routed {
        return "Tunnel dev.whalias.tunnel is up and 10.254.253.0/24 is routed."
    }
    if running {
        return "Tunnel dev.whalias.tunnel is running and the route is missing."
    }
    if loaded {
        return "Tunnel dev.whalias.tunnel is loaded and not running."
    }
    return "Tunnel dev.whalias.tunnel is not running."
}

/// Returns the utun interface only when `route -n get` matched the exact
/// 10.254.253.0/24 route (never a default route on another VPN's utun).
func stableRouteInterface(_ output: String) -> String? {
    var dest = ""
    var mask = ""
    var nic = ""
    for line in output.split(separator: "\n") {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count == 2 else { continue }
        switch fields[0] {
        case "destination:":
            dest = String(fields[1])
        case "mask:":
            mask = String(fields[1])
        case "interface:":
            nic = String(fields[1])
        default:
            break
        }
    }
    guard dest == "10.254.253.0", mask == "255.255.255.0", nic.hasPrefix("utun") else { return nil }
    let unit = nic.dropFirst("utun".count)
    guard !unit.isEmpty, unit.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
    return nic
}

@MainActor
func showMainWindow() {
    showWhaliasInDock()
    for window in NSApp.windows where window.title == "Whalias" || window.identifier?.rawValue == "main" {
        window.makeKeyAndOrderFront(nil)
        return
    }
    NotificationCenter.default.post(name: .whaliasOpenWindow, object: nil)
}

@MainActor
func shutdownWhaliasAndExit() async {
    let finished = await AppModel.shared.removeControllerForShutdown()
    guard finished else {
        let message = AppModel.shared.error
        guard !message.isEmpty, !whaliasMainWindowIsVisible() else { return }
        showWhaliasInDock()
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        refreshWhaliasDockVisibility()
        return
    }
    WhaliasExit.allow = true
    NSApp.terminate(nil)
}

@MainActor
func whaliasHasVisibleWindow() -> Bool {
    NSApp.windows.contains { window in
        window.isVisible && window.level == .normal
    }
}

/// Only the main window shows `AppModel.error`. Settings does not.
@MainActor
func whaliasMainWindowIsVisible() -> Bool {
    NSApp.windows.contains { window in
        window.isVisible && (window.title == "Whalias" || window.identifier?.rawValue == "main")
    }
}

@MainActor
func confirmShutdownWhalias() {
    let dockWasHidden = !whaliasHasVisibleWindow()
    showWhaliasInDock()
    let alert = NSAlert()
    alert.messageText = "Shutdown Whalias?"
    alert.informativeText = "This stops and removes the Whalias controller container."
    alert.addButton(withTitle: "Shutdown Whalias")
    alert.addButton(withTitle: "Cancel")
    if alert.runModal() == .alertFirstButtonReturn {
        Task { await shutdownWhaliasAndExit() }
    } else if dockWasHidden {
        refreshWhaliasDockVisibility()
    }
}

extension AppModel {
    /// What the toolbar pill, the menu bar, and the list area are allowed to say.
    enum Attention: Equatable {
        case checking
        case dockerMissing
        case dockerDown
        case notInstalled
        case controllerDown
        case tunnelDown
        case lookupsMissing
        case ready
    }

    var controllerIsRunning: Bool { controllerRunning }

    var tunnelIsUp: Bool {
        tunnelSummary.contains("is up and")
    }

    var nameLookupsInstalled: Bool {
        resolverSummary == "Resolver wha.internal is installed."
    }

    var attention: Attention {
        if dockerSummary == "Checking Docker…" {
            return .checking
        }
        if dockerBinary == nil {
            return .dockerMissing
        }
        if !engineUp {
            return .dockerDown
        }
        if !installed {
            return .notInstalled
        }
        if !controllerRunning {
            return .controllerDown
        }
        if !tunnelIsUp {
            return .tunnelDown
        }
        if !nameLookupsInstalled {
            return .lookupsMissing
        }
        return .ready
    }

    var statusPhrase: String {
        switch attention {
        case .checking:
            "Checking…"
        case .dockerMissing:
            "Docker was not found"
        case .dockerDown:
            "Docker is not running"
        case .notInstalled:
            "Not installed yet"
        case .controllerDown:
            switch controllerState {
            case "missing":
                "Controller is missing"
            case "unlabeled":
                "Controller name is taken"
            default:
                "Controller is not running"
            }
        case .tunnelDown:
            "Tunnel is down"
        case .lookupsMissing:
            "Name lookups are missing"
        case .ready:
            "All set"
        }
    }

    /// The tunnel row in the status popover. The launchd label stays in
    /// `tunnelSummary` for Settings, and out of this sentence.
    var tunnelPhrase: String {
        if tunnelSummary.hasPrefix("Checking") {
            return "Checking the tunnel…"
        }
        if tunnelIsUp {
            return "The tunnel is up."
        }
        if tunnelSummary.contains("route is missing") {
            return "The tunnel is running and the route is missing."
        }
        if tunnelSummary.contains("loaded and not running") {
            return "The tunnel is loaded and not running."
        }
        return "The tunnel is not running."
    }

    var lookupsPhrase: String {
        resolverSummary.isEmpty ? "Checking name lookups…" : resolverSummary
    }

    /// Another installed copy, when this window is not the one the tunnel checks.
    var otherInstalledCopy: String? {
        if case .otherCopy(let path) = appPathState() {
            return path
        }
        return nil
    }
}
