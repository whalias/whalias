import Foundation

struct CommandOutput: Sendable {
    var status: Int32
    var stdout: String
    var stderr: String
}

private final class PipeReader: @unchecked Sendable {
    let handle: FileHandle
    var data = Data()

    init(_ handle: FileHandle) {
        self.handle = handle
    }
}

/// Runs a program with arguments. There is no shell. Callers never pass `-t`
/// to `docker exec`. Both pipes are drained while the program runs; a full
/// pipe would otherwise stop the program before it exits.
func runCommand(_ executable: String, _ arguments: [String]) -> CommandOutput {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    do {
        try process.run()
    } catch {
        return CommandOutput(status: 127, stdout: "", stderr: error.localizedDescription)
    }
    let errReader = PipeReader(err.fileHandleForReading)
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
        errReader.data = errReader.handle.readDataToEndOfFile()
        group.leave()
    }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()
    let stdout = String(data: outData, encoding: .utf8) ?? ""
    let stderr = String(data: errReader.data, encoding: .utf8) ?? ""
    return CommandOutput(status: process.terminationStatus, stdout: stdout, stderr: stderr)
}

/// The user's docker client. Absolute locations first, then the user's PATH.
/// This does not look in /Applications/Docker.app.
func findDocker() -> String? {
    let fixed = ["/opt/homebrew/bin/docker", "/usr/local/bin/docker", "/usr/bin/docker"]
    for path in fixed where FileManager.default.isExecutableFile(atPath: path) {
        return path
    }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for directory in path.split(separator: ":") where !directory.isEmpty {
        let candidate = "\(directory)/docker"
        if candidate.contains("/Applications/Docker.app/") {
            continue
        }
        if FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
    }
    return nil
}

struct DockerSnapshot: Sendable {
    var binary: String?
    var engineUp: Bool
    var context: String
    var socket: String
    var controller: String
    var names: [ListedName]
    var listError: String
}

struct ListedName: Decodable, Identifiable, Hashable, Sendable {
    var name: String
    var container: String
    var source: String
    var running: Bool
    var address: String
    var dnat: String?
    var url: String?
    var certificate: String?

    var id: String { name + "\t" + container + "\t" + source }
}

struct NameDocument: Decodable {
    var schemaVersion: Int
    var names: [ListedName]
}

func inspectDocker() -> DockerSnapshot {
    guard let binary = findDocker() else {
        return DockerSnapshot(binary: nil, engineUp: false, context: "", socket: "", controller: "missing", names: [], listError: "Docker client was not found.")
    }
    let info = runCommand(binary, ["info", "--format", "{{.ServerVersion}}"])
    let context = runCommand(binary, ["context", "show"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    let socket = runCommand(binary, ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"]).stdout
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let engineUp = info.status == 0 && !info.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    guard engineUp else {
        return DockerSnapshot(binary: binary, engineUp: false, context: context, socket: socket, controller: "missing", names: [], listError: "")
    }
    let state = runCommand(binary, ["container", "inspect", "--format", "{{.State.Status}}\t{{index .Config.Labels \"dev.whalias.role\"}}", "whalias"])
    let controller: String
    if state.status != 0 {
        controller = "missing"
    } else {
        let line = state.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        let status = parts.first.map(String.init) ?? ""
        let role = parts.count >= 2 ? String(parts[1]) : ""
        if role != "controller" {
            return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: "unlabeled", names: [], listError: "A container named whalias exists without the dev.whalias.role=controller label.")
        }
        controller = status
    }
    if controller != "running" {
        return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "")
    }
    let listed = runCommand(binary, ["exec", "whalias", "whalias", "ls", "--json"])
    guard listed.status == 0 else {
        return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: listed.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if listed.stdout.lowercased().contains("http://") {
        return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list contains an http URL.")
    }
    do {
        let document = try JSONDecoder().decode(NameDocument.self, from: Data(listed.stdout.utf8))
        guard document.schemaVersion == 1 else {
            return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list is not schema version 1.")
        }
        for item in document.names {
            guard isValidListedName(item.name) else {
                return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list has an invalid wha.internal name.")
            }
            if (item.url == nil) != (item.certificate == nil) {
                return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list must omit url and certificate together.")
            }
            if item.url != nil, openURL(name: item.name, url: item.url, certificate: item.certificate) == nil {
                return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list has an invalid url or certificate.")
            }
        }
        return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: document.names, listError: "")
    } catch {
        return DockerSnapshot(binary: binary, engineUp: true, context: context, socket: socket, controller: controller, names: [], listError: "The controller list could not be read.")
    }
}

func dockerArguments(image: String, keysMount: String) -> [String] {
    [
        "run", "-d",
        "--name", "whalias",
        "--network", "whalias",
        "--restart=always",
        "--privileged",
        "--label", "dev.whalias.role=controller",
        // OrbStack uses this label for the container icon.
        "--label", "dev.orbstack.icon=https://whalias.dev/assets/logo.svg",
        "--env-file", "/etc/whalias/config.env",
        "-v", "/var/run/docker.sock:/var/run/docker.sock",
        "-v", "\(keysMount):/keys",
        "-v", "whalias-data:/data",
        "-p", "127.0.0.1:5387:5387/tcp",
        "-p", "127.0.0.1:5387:5387/udp",
        "-p", "127.0.0.1::51820/udp",
        image,
        "controller",
    ]
}

/// The same bind source setup uses. URL.resolvingSymlinksInPath drops the
/// /private prefix, so realpath is used instead.
func keysMountPath() -> String {
    let path = "/var/lib/whalias/keys"
    guard let resolved = realpath(path, nil) else { return path }
    let real = String(cString: resolved)
    free(resolved)
    return real == "/private/var/lib/whalias/keys" ? real : path
}

func controllerImage(source: String) -> String? {
    if source == "local" {
        return "whalias:local"
    }
    if ReleaseImage.isPlaceholder {
        return nil
    }
    return ReleaseImage.reference
}
