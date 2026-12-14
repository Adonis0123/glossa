import AppKit
import ApplicationServices
import CoreGraphics
import GlossaCore

/// Checks, requests and explains the macOS permissions capture needs.
public enum Permissions {
    public static func isGranted(_ permission: Permission) -> Bool {
        switch permission {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    /// Shows the system prompt if the permission has not been decided. Returns whether it is granted now.
    @discardableResult
    public static func request(_ permission: Permission) -> Bool {
        switch permission {
        case .accessibility:
            // kAXTrustedCheckOptionPrompt; the literal avoids a non-Sendable global.
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        }
    }

    /// The Privacy & Security pane for a permission.
    public static func settingsURL(for permission: Permission) -> URL {
        let anchor = switch permission {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)")!
    }

    @MainActor
    public static func openSettings(for permission: Permission) {
        NSWorkspace.shared.open(settingsURL(for: permission))
    }
}
