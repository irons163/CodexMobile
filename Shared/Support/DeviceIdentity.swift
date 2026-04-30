import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum DeviceIdentity {
    private static let deviceIDKey = "CodexMobile.deviceID"

    static var id: String {
        if let existing = UserDefaults.standard.string(forKey: deviceIDKey) {
            return existing
        }

        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: deviceIDKey)
        return newID
    }

    @MainActor
    static var displayName: String {
        #if os(iOS)
        UIDevice.current.name
        #elseif os(macOS)
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        ProcessInfo.processInfo.hostName
        #endif
    }

    static func capabilities(for role: DeviceRole) -> [String] {
        switch role {
        case .controller:
            ["task.create", "task.review", "approval.respond"]
        case .macCompanion:
            ["task.poll", "task.execute.dry-run", "event.write"]
        }
    }
}
