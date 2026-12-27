import SwiftUI
import AppKit

// MARK: - Full Disk Access
//
// There is no public API that simply answers "do I have FDA". Our best-effort
// protected-path probe runs only after an explicit Check Access action. Merely
// opening onboarding or Settings must not touch a protected folder.

/// How the Full Disk Access answer reads in Settings, including "not checked yet".
enum FDACheck {
    static func label(for status: FullDiskAccess.Status?) -> String {
        switch status {
        case .granted: "Full Disk Access appears granted"
        case .denied: "Protected-folder access was denied"
        case .unknown: "Full Disk Access could not be determined"
        case nil: "Full Disk Access has not been checked"
        }
    }

    static func color(for status: FullDiskAccess.Status?) -> Color {
        switch status {
        case .granted: .green
        case .denied: .orange
        case .unknown, nil: .secondary
        }
    }
}

// MARK: - Welcome

struct OnboardingView: View {
    static let completedKey = "FastMac.OnboardingCompleted"
    static var shouldShow: Bool { !UserDefaults.standard.bool(forKey: completedKey) }

    /// The host closes the sheet.
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.lg) {
            HStack(spacing: DS.Space.sm) {
                IconPlate(symbol: "waveform.path.ecg", tint: DS.Palette.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to FastMac").font(.dsTitle)
                    Text("It lives in your menu bar.").font(.dsBody).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: DS.Space.md) {
                point("sparkles", "Clean in one click", "It lists files no tool can use again. You confirm once, and they are deleted for good.")
                point("memorychip", "See what holds memory", "By project, with servers nobody is using.")
                point("lock", "Nothing leaves this Mac", "No account and no tracking.")
            }
            HStack {
                Button("Full Disk Access…") { FullDiskAccess.openSettings() }
                    .buttonStyle(DSButtonStyle(kind: .secondary))
                    .help("Optional. Without it, a scan cannot measure protected folders such as Mail.")
                Spacer()
                Button("Get started") { onDismiss() }
                    .buttonStyle(DSButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.lg)
        .frame(width: 440)
        // Closing the window counts as having seen it. Nothing is turned on here.
        .onAppear { UserDefaults.standard.set(true, forKey: Self.completedKey) }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(DS.Palette.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.dsBodyEmphasis)
                Text(detail).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
