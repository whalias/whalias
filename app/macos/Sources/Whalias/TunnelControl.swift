import Foundation

/// Talks to the running tunnel helper. The helper listens by reading
/// `/var/run/whalias/ctrl/request` and answering in `reply`. Start, stop, and
/// restart close or open the WireGuard tunnel. They do not restart the
/// launchd job, so they do not ask for an administrator password.
enum TunnelControl {
    static let directory = "/var/run/whalias/ctrl"

    /// The word the helper replied with, such as `pong`, `ok`, or `down`.
    /// Nil when the helper did not answer.
    static func send(_ command: String) async -> String? {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
        let request = directory + "/request"
        let reply = directory + "/reply"
        let temporary = directory + "/request." + token
        let files = FileManager.default
        guard files.fileExists(atPath: directory) else { return nil }
        do {
            try (token + " " + command + "\n").write(toFile: temporary, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        for _ in 0..<20 {
            if !files.fileExists(atPath: request) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if files.fileExists(atPath: request) {
            try? files.removeItem(atPath: temporary)
            return nil
        }
        do {
            try files.moveItem(atPath: temporary, toPath: request)
        } catch {
            try? files.removeItem(atPath: temporary)
            return nil
        }
        for _ in 0..<80 {
            if let text = try? String(contentsOfFile: reply, encoding: .utf8) {
                let line = text.split(separator: "\n").first.map(String.init) ?? ""
                let parts = line.split(separator: " ")
                if parts.count == 2, parts[0] == Substring(token) {
                    return String(parts[1])
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}
