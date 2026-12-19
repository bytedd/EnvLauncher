import SwiftUI

enum BannerStyle: Sendable {
    case info
    case success
    case warning
    case error

    var color: Color {
        switch self {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    var iconName: String {
        switch self {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }
}

struct StatusBanner: Equatable, Sendable {
    let style: BannerStyle
    let message: String
}

/// Cached filesystem existence flags for a profile to eliminate `stat()` syscalls during SwiftUI re-renders.
struct ProfileDiskStatus: Equatable, Sendable {
    let appExists: Bool
    let wrapperExists: Bool
}

enum SidebarSelection: Hashable, Sendable {
    case globalVariables
    case profile(UUID)
}

enum BatchImportTarget: Sendable {
    case selectedProfile
    case globalVariables
}
