import SwiftUI

/// How bad the worst case is for a command that runs with the Mac password.
enum Risk: Int, Comparable, CaseIterable {

    /// Regenerates on its own. You pay a re-download or a rebuild, nothing else.
    case safe = 0

    /// Real data, but replaceable or recoverable. You will notice it went.
    case caution = 1

    /// Hard to undo, or changes how the machine behaves. Read before pressing.
    case risky = 2

    static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
}

/// An action the user can take, with its consequences attached rather than implied.
struct RiskNote {
    let risk: Risk
    /// What actually happens, in plain language. Concrete, not reassuring.
    let what: String
    /// How to get back to where you were. "Cannot be undone" is a valid answer.
    let undo: String

    init(_ risk: Risk, what: String, undo: String) {
        self.risk = risk
        self.what = what
        self.undo = undo
    }

    static let spotlightRebuild = RiskNote(.risky,
        what: "macOS throws the search index away and builds a new one. Until that is done, often hours later, search misses files and the Mac runs warm.",
        undo: "Nothing to undo. Start it when you do not need the Mac for a while.")
}

// MARK: - Checks

enum RiskSelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ label: String, _ ok: Bool) {
            out.append("\(ok ? "PASS" : "FAIL")  \(label)")
        }

        check("spotlight rebuild is rated risky", RiskNote.spotlightRebuild.risk == .risky)
        check("levels are ordered", Risk.safe < Risk.caution && Risk.caution < Risk.risky)

        return out
    }
}
