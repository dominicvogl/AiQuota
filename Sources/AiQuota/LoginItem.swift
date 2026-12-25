import Foundation
import ServiceManagement

/// "Launch at login" for the app bundle. Also reachable from the command line
/// (`AiQuota --login-item on|off|status`), so it can be checked without clicking through the menu.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static var statusName: String {
        switch SMAppService.mainApp.status {
        case .notRegistered: return "off"
        case .enabled: return "on"
        case .requiresApproval: return "waiting for approval in System Settings > General > Login Items"
        case .notFound: return "not available (app bundle not found)"
        @unknown default: return "unknown"
        }
    }

    /// Returns false if the request could not be carried out.
    static func run(_ command: String) -> Bool {
        do {
            switch command {
            case "on": try set(true)
            case "off": try set(false)
            case "status": break
            default:
                print("usage: --login-item on|off|status")
                return false
            }
        } catch {
            print("login item: failed – \(error.localizedDescription)")
            return false
        }
        print("login item: \(statusName)")
        return true
    }
}
