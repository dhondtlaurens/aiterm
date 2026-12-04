import Foundation

/// Which sidebar badges print their detail beside their mark, and how those marks are inked. A badge
/// whose detail is off keeps its mark, its click and its tooltip; it only stops spending width on
/// the text. The details are on by default but the Jira project count; the brand colours are off.
public struct BadgeDetails: Equatable, Sendable {
    /// The linked Jira project count on a project header, `2`. Off by default: it never changes while you work, so the
    /// header draws the mark alone until someone asks for it (4 Dec 2026).
    public var jiraProject: Bool
    /// The ticket key on a task row, `SHOP-412`.
    public var jiraTicket: Bool
    /// The merge-request number on a review row, `!87`.
    public var mergeRequest: Bool
    /// The lines changed on the VS Code badge, `+12 −3`.
    public var diff: Bool
    /// The Jira, GitLab, GitHub and VS Code marks in their vendor's colours. Off, each takes the ink
    /// of the words beside it, so the only colour on a row is its status.
    public var brandColours: Bool

    public init(jiraProject: Bool = false, jiraTicket: Bool = true, mergeRequest: Bool = true, diff: Bool = true,
                brandColours: Bool = false) {
        self.jiraProject = jiraProject
        self.jiraTicket = jiraTicket
        self.mergeRequest = mergeRequest
        self.diff = diff
        self.brandColours = brandColours
    }
}

/// How large the sidebar is drawn: Apple's own sizes, or one of two steps up. Only the
/// preference and its order live here; the factor each step draws at is the design system's
/// (`InterfaceScale`, in `AiTermUI`).
public enum InterfaceSize: String, CaseIterable, Sendable {
    case standard, large, extraLarge

    public var title: String {
        switch self {
        case .standard: "Actual Size"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }

    /// The next step up, or `nil` at the largest.
    public var bigger: InterfaceSize? { step(1) }
    /// The next step down, or `nil` at Actual Size.
    public var smaller: InterfaceSize? { step(-1) }

    private func step(_ delta: Int) -> InterfaceSize? {
        let all = Self.allCases, index = all.firstIndex(of: self)! + delta
        return all.indices.contains(index) ? all[index] : nil
    }
}

/// Preferences for the terminal windows AiTerm creates and the sidebar that drives them.
///
/// These live in `UserDefaults`: unlike credentials, they are not secrets and should be available
/// before the daemon has started. Every call names its `defaults` — the app's `InterfacePreferences`
/// is the one caller — so a test never reads or writes the developer's own by omission.
public enum InterfaceSettings {
    private static let matchItermBackgroundKey = "matchItermBackground"
    private static let interfaceSizeKey = "interfaceSize"
    private static let badgeDetailKeys = (jiraProject: "badgeDetail.jiraProject", jiraTicket: "badgeDetail.jiraTicket",
                                          mergeRequest: "badgeDetail.mergeRequest", diff: "badgeDetail.diff")
    private static let badgeBrandColoursKey = "badge.brandColours"

    /// Whether AiTerm's terminals match its look: the sidebar's background, and text that grows with the
    /// sidebar size. On until turned off; the key keeps the name it had when it was the background alone,
    /// so a switch someone turned off stays off.
    public static func matchItermBackground(defaults: UserDefaults) -> Bool {
        defaults.object(forKey: matchItermBackgroundKey) as? Bool ?? true
    }

    public static func saveMatchItermBackground(_ enabled: Bool, defaults: UserDefaults) {
        defaults.set(enabled, forKey: matchItermBackgroundKey)
    }

    /// A detail whose key was never written reads as its default: on, so every badge prints its text until one is
    /// turned off, but the Jira project count. The brand colours read as off until they are asked for.
    public static func badgeDetails(defaults: UserDefaults) -> BadgeDetails {
        func read(_ key: String, default value: Bool = true) -> Bool { defaults.object(forKey: key) as? Bool ?? value }
        return BadgeDetails(jiraProject: read(badgeDetailKeys.jiraProject, default: false), jiraTicket: read(badgeDetailKeys.jiraTicket),
                            mergeRequest: read(badgeDetailKeys.mergeRequest), diff: read(badgeDetailKeys.diff),
                            brandColours: defaults.bool(forKey: badgeBrandColoursKey))
    }

    /// Default until changed. A value this version does not know also reads as Default.
    public static func interfaceSize(defaults: UserDefaults) -> InterfaceSize {
        defaults.string(forKey: interfaceSizeKey).flatMap(InterfaceSize.init(rawValue:)) ?? .standard
    }

    public static func saveInterfaceSize(_ size: InterfaceSize, defaults: UserDefaults) {
        defaults.set(size.rawValue, forKey: interfaceSizeKey)
    }

    public static func saveBadgeDetails(_ details: BadgeDetails, defaults: UserDefaults) {
        defaults.set(details.jiraProject, forKey: badgeDetailKeys.jiraProject)
        defaults.set(details.jiraTicket, forKey: badgeDetailKeys.jiraTicket)
        defaults.set(details.mergeRequest, forKey: badgeDetailKeys.mergeRequest)
        defaults.set(details.diff, forKey: badgeDetailKeys.diff)
        defaults.set(details.brandColours, forKey: badgeBrandColoursKey)
    }
}
