import AppKit
import Foundation

enum PrivilegedError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "The administrator password was not entered."
        case .failed(let text):
            return text
        }
    }
}

enum Privileged {
    /// One administrator prompt. The app process stays the logged-in user.
    /// osascript runs in its own process, so a long setup does not hold the
    /// main thread; callers run this off the main actor.
    static func run(_ shellCommand: String) throws -> String {
        if shellCommand.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
            throw PrivilegedError.failed("The privileged command contains a control character.")
        }
        let source = "do shell script \(appleString(shellCommand)) with administrator privileges without altering line endings"
        let result = runCommand("/usr/bin/osascript", ["-e", source])
        if result.status == 0 {
            return result.stdout.trimmingCharacters(in: .newlines)
        }
        if result.stderr.contains("(-128)") {
            throw PrivilegedError.cancelled
        }
        throw PrivilegedError.failed(appleScriptMessage(result.stderr))
    }
}

/// osascript reports "0:42: execution error: <message> (<number>)".
func appleScriptMessage(_ stderr: String) -> String {
    var text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = text.range(of: "execution error: ") {
        text = String(text[range.upperBound...])
    }
    if let open = text.range(of: " (", options: .backwards), text.hasSuffix(")") {
        text = String(text[..<open.lowerBound])
    }
    return text.isEmpty ? "The privileged step failed." : text
}

func shellQuote(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func appleString(_ text: String) -> String {
    let escaped = text
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"" + escaped + "\""
}

func bundledScript() throws -> String {
    guard let url = Bundle.main.url(forResource: "bootstrap", withExtension: "sh") else {
        throw PathError.message("This copy of Whalias is missing bootstrap.sh.")
    }
    return url.path
}

func privilegedCommand(_ command: String, source: String, localDir: String, socket: String) throws -> String {
    let script = try bundledScript()
    let docker = findDocker() ?? ""
    let app = try recordableAppPath()
    let parts = [
        "/bin/sh", script, command,
        "--app", app,
        "--docker", docker,
        "--socket", socket,
        "--source", source,
        "--local-dir", localDir,
        "--user", NSUserName(),
        "--uid", String(getuid()),
        "--gid", String(getgid()),
        "--home", NSHomeDirectory(),
        "--digest", ReleaseImage.digest,
    ]
    return parts.map(shellQuote).joined(separator: " ")
}
