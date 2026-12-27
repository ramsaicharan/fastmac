import Foundation

/// The six places in the sidebar. A place with more than one tab shows them at the top.
enum Place: String, CaseIterable, Identifiable {
    case overview, clean, memory, disk, apps, tools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .clean: "Clean"
        case .memory: "Memory"
        case .disk: "Disk"
        case .apps: "Apps"
        case .tools: "Tools"
        }
    }

    var icon: String {
        switch self {
        case .overview: "heart.text.square"
        case .clean: "sparkles"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .apps: "square.grid.2x2"
        case .tools: "wrench.and.screwdriver"
        }
    }

    var tabs: [ViewKind] { ViewKind.allCases.filter { $0.place == self } }
}

/// Everything the window can show, in tab order.
enum ViewKind: String, CaseIterable, Identifiable {
    case health, activity
    case cleanup, aiStorage
    case projects, performance
    case folders, treemap, top, dupes, history
    case apps, startup
    case maintenance, advanced

    var id: String { rawValue }

    var place: Place {
        switch self {
        case .health, .activity: .overview
        case .cleanup, .aiStorage: .clean
        case .projects, .performance: .memory
        case .folders, .treemap, .top, .dupes, .history: .disk
        case .apps, .startup: .apps
        case .maintenance, .advanced: .tools
        }
    }

    /// What the tab says.
    var title: String {
        switch self {
        case .health: "Now"
        case .activity: "Over time"
        case .cleanup: "Clean up"
        case .aiStorage: "AI models"
        case .projects: "By project"
        case .performance: "Processes"
        case .folders: "Folders"
        case .treemap: "Map"
        case .top: "Largest"
        case .dupes: "Duplicates"
        case .history: "Past scans"
        case .apps: "Installed"
        case .startup: "Startup"
        case .maintenance: "Maintenance"
        case .advanced: "System"
        }
    }

    /// The same, where nothing around it says which place it is in.
    var fullTitle: String {
        switch self {
        case .health: "Overview"
        case .cleanup: "Clean"
        case .projects: "Memory"
        case .folders: "Disk"
        case .apps: "Apps"
        default: "\(place.title): \(title)"
        }
    }

    var icon: String {
        switch self {
        case .activity: "chart.xyaxis.line"
        case .aiStorage: "cpu"
        case .performance: "speedometer"
        case .treemap: "square.grid.3x3.fill"
        case .top: "chart.bar.fill"
        case .dupes: "doc.on.doc"
        case .history: "clock.arrow.circlepath"
        case .startup: "power"
        case .advanced: "gauge.with.dots.needle.50percent"
        default: place.icon
        }
    }

    /// Screens that walk through the scanned folders and share the breadcrumb bar.
    var isTree: Bool { [.folders, .treemap, .top].contains(self) }

    /// Screens built from a finished folder scan. All others read the Mac directly, so they
    /// never wait for one.
    var needsScan: Bool { isTree || self == .dupes }
}
