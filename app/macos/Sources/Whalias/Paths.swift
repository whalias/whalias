import Foundation

/// The Docker Hub image this app pulls. Tag 0.1.3, published for linux/arm64.
enum ReleaseImage {
    static let digest = "sha256:24c75324f61ad156f278e8bbc2841196cca6df58f365161ec79592876066d305"
    static let reference = "docker.io/whalias/whalias@\(digest)"

    static var isPlaceholder: Bool {
        digest == "sha256:" + String(repeating: "0", count: 64)
    }
}

enum HostPaths {
    static let config = "/etc/whalias/config.env"
    static let ca = "/etc/whalias/ca.pem"
    /// Present after Remove CA trust. Repair does not trust the CA again
    /// while it exists.
    static let caUntrusted = "/etc/whalias/ca.untrusted"
    static let dataVolume = "/System/Volumes/Data"
    static let resolver = "/etc/resolver/wha.internal"
    static let plist = "/Library/LaunchDaemons/dev.whalias.tunnel.plist"
    static let helper = "/usr/local/libexec/whalias/helper.sh"
    static let command = "/usr/local/bin/whalias"
    static let appPath = "/var/lib/whalias/app.path"
    static let dockerHost = "/var/lib/whalias/docker.host"
    static let hosts = "/etc/hosts"
    static let hostsBegin = "# BEGIN Whalias"
    static let hostsEnd = "# END Whalias"
    static let resolverText = "nameserver 127.0.0.1\nport 5387\n"
}

enum PathError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

/// An app.path line: this bundle's real path with no links, absolute, ending
/// in .app, no control character, no empty, "." or ".." component, a non-empty
/// bundle name, and on the startup disk. The root helper uninstalls Whalias
/// when the recorded bundle is gone at boot, so a translocated copy, a disk
/// image, or an external volume is refused.
func recordableAppPath() throws -> String {
    let raw = Bundle.main.bundlePath
    if raw.contains("AppTranslocation") {
        throw PathError.message("Whalias is in an App Translocation folder. Move it to /Applications and open that copy.")
    }
    guard let resolved = realpath(raw, nil) else {
        throw PathError.message("The app bundle path could not be resolved.")
    }
    let path = String(cString: resolved)
    free(resolved)
    try validateAppPath(path)
    try requireStartupDisk(path)
    return path
}

func validateAppPath(_ path: String) throws {
    if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
        throw PathError.message("The app path has a control character.")
    }
    if !path.hasPrefix("/") || !path.hasSuffix(".app") {
        throw PathError.message("The app path must be an absolute path ending in .app.")
    }
    if path.contains("//") || path.contains("AppTranslocation") {
        throw PathError.message("The app path is not a path this install can record.")
    }
    if path.lowercased().hasPrefix("/volumes/") {
        throw PathError.message("Whalias is running from a disk image or an external volume. Move it to /Applications and open that copy.")
    }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.first == "" else {
        throw PathError.message("The app path must be absolute.")
    }
    for part in parts.dropFirst() {
        if part.isEmpty || part == "." || part == ".." {
            throw PathError.message("The app path has an empty, . or .. component.")
        }
    }
    if parts.last == ".app" {
        throw PathError.message("The app bundle has an empty name.")
    }
}

func requireStartupDisk(_ path: String) throws {
    var bundle = stat()
    var data = stat()
    guard stat(path, &bundle) == 0, stat(HostPaths.dataVolume, &data) == 0 else {
        throw PathError.message("The app bundle could not be checked.")
    }
    if bundle.st_dev != data.st_dev {
        throw PathError.message("Whalias is not on the startup disk. Move it to /Applications and open that copy.")
    }
}

/// The bundle app.path names, or nil when the record is missing, untrusted, or
/// is not exactly one line holding a path the helper would accept.
func recordedAppPath() -> String? {
    var st = stat()
    guard lstat(HostPaths.appPath, &st) == 0 else { return nil }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    guard st.st_uid == 0, (st.st_mode & 0o022) == 0 else { return nil }
    guard let text = try? String(contentsOfFile: HostPaths.appPath, encoding: .utf8), text.hasSuffix("\n") else {
        return nil
    }
    let line = String(text.dropLast())
    if line.contains("\n") || line.contains("\r") { return nil }
    guard (try? validateAppPath(line)) != nil else { return nil }
    return line
}

func validateSocket(_ socket: String) -> Bool {
    let text = socket.trimmingCharacters(in: .newlines)
    guard text == socket.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
    guard text.hasPrefix("unix:///") else { return false }
    guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
    guard !text.contains(" ") && !text.contains("\n") && !text.contains("..") else { return false }
    let path = String(text.dropFirst("unix://".count))
    var st = stat()
    guard stat(path, &st) == 0 else { return false }
    return (st.st_mode & S_IFMT) == S_IFSOCK
}

func validateLocalDirectory(_ path: String) -> Bool {
    if path != path.trimmingCharacters(in: .whitespacesAndNewlines) || !path.hasPrefix("/") {
        return false
    }
    if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
        return false
    }
    if path.contains("//") || path.contains("=") || path.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
        return false
    }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    if parts.first != "" { return false }
    for part in parts.dropFirst() {
        if part.isEmpty || part == "." || part == ".." { return false }
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
        return false
    }
    return FileManager.default.fileExists(atPath: path + "/Dockerfile")
}

func isStableAddress(_ address: String) -> Bool {
    let parts = address.split(separator: ".")
    guard parts.count == 4, parts[0] == "10", parts[1] == "254", parts[2] == "253" else { return false }
    guard let last = Int(parts[3]), (1...254).contains(last) else { return false }
    return parts.allSatisfy { Int($0) != nil && $0.count == String(Int($0) ?? -1).count }
}

func isValidListedName(_ name: String) -> Bool {
    guard name.count <= 253, name.hasSuffix(".wha.internal"), name != ".wha.internal" else { return false }
    for label in name.split(separator: ".", omittingEmptySubsequences: false) {
        guard !label.isEmpty, label.count <= 63 else { return false }
        if label.first == "-" || label.last == "-" { return false }
        for scalar in label.unicodeScalars {
            let v = scalar.value
            let lower = v >= 0x61 && v <= 0x7a
            let digit = v >= 0x30 && v <= 0x39
            if !lower && !digit && v != 0x2d {
                return false
            }
        }
    }
    return true
}

func openURL(name: String, url: String?, certificate: String?) -> String? {
    guard isValidListedName(name) else { return nil }
    guard let url, let certificate else { return nil }
    guard certificate == "whalias" || certificate == "container" else { return nil }
    guard url == "https://" + name else { return nil }
    guard !url.lowercased().contains("http://") else { return nil }
    return url
}

func parseConfig(_ text: String) -> (source: String, localDir: String) {
    var source = "dockerhub"
    var localDir = ""
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
        guard pair.count == 2 else { continue }
        switch pair[0] {
        case "WHALIAS_IMAGE_SOURCE":
            if pair[1] == "local" || pair[1] == "dockerhub" {
                source = pair[1]
            }
        case "WHALIAS_LOCAL_DIR":
            localDir = pair[1]
        default:
            break
        }
    }
    return (source, localDir)
}

func hostsBlockIsOn(_ text: String) -> Bool {
    var inside = false
    var found = false
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if line == HostPaths.hostsBegin {
            if inside { return false }
            inside = true
            found = true
            continue
        }
        if line == HostPaths.hostsEnd {
            if !inside { return false }
            inside = false
        }
    }
    return found && !inside
}
