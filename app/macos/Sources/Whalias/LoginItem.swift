import Foundation
import ServiceManagement

/// Starts this copy of Whalias at login. The app is not copied anywhere.
@MainActor
enum WhaliasLoginItem {
    static let choiceKey = "startWhaliasAtLogin"

    enum Outcome {
        case on
        case needsApproval
        case failed(String)
    }

    /// The last register or unregister failure. Empty when the last call succeeded.
    static var failure: String?

    static var needsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// A stored off stays off. Before any choice, the toggle is on only when registration is actually in place.
    static var isOn: Bool {
        if UserDefaults.standard.object(forKey: choiceKey) == nil {
            let status = SMAppService.mainApp.status
            return status == .enabled || status == .requiresApproval
        }
        return UserDefaults.standard.bool(forKey: choiceKey)
    }

    /// First launch has no stored choice, so the login item is registered. The default is on.
    static func registerIfNeverChosen() {
        guard UserDefaults.standard.object(forKey: choiceKey) == nil else { return }
        switch register() {
        case .on, .needsApproval:
            UserDefaults.standard.set(true, forKey: choiceKey)
        case .failed:
            break
        }
    }

    static func register() -> Outcome {
        do {
            try SMAppService.mainApp.register()
        } catch {
            return outcome(after: error)
        }
        return outcomeFromStatus()
    }

    static func unregister() -> Outcome {
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            if SMAppService.mainApp.status == .notRegistered {
                failure = nil
                return .on
            }
            failure = error.localizedDescription
            return .failed(error.localizedDescription)
        }
        failure = nil
        return .on
    }

    private static func outcome(after error: Error) -> Outcome {
        let status = SMAppService.mainApp.status
        if status == .enabled {
            failure = nil
            return .on
        }
        if status == .requiresApproval {
            failure = nil
            return .needsApproval
        }
        failure = error.localizedDescription
        return .failed(error.localizedDescription)
    }

    private static func outcomeFromStatus() -> Outcome {
        if SMAppService.mainApp.status == .requiresApproval {
            failure = nil
            return .needsApproval
        }
        failure = nil
        return .on
    }
}
