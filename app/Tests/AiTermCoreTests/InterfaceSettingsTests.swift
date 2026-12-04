import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

@Suite struct InterfaceSettingsTests {
    /// On until turned off, and a switch turned off stays off.
    @Test func matchItermBackgroundDefaultsOnAndRoundTrips() {
        let defaults = ScratchDefaults.make()
        #expect(InterfaceSettings.matchItermBackground(defaults: defaults))
        InterfaceSettings.saveMatchItermBackground(false, defaults: defaults)
        #expect(!InterfaceSettings.matchItermBackground(defaults: defaults))
        InterfaceSettings.saveMatchItermBackground(true, defaults: defaults)
        #expect(InterfaceSettings.matchItermBackground(defaults: defaults))
    }

    /// Every detail is on until turned off, but the Jira project count on a project heading: it never changes while you
    /// work, so the heading draws the mark alone until someone asks for the count (4 Dec 2026).
    @Test func everyBadgeDetailButTheProjectCountDefaultsOnAndRoundTripsOnItsOwn() {
        let defaults = ScratchDefaults.make()
        #expect(InterfaceSettings.badgeDetails(defaults: defaults) == BadgeDetails())
        #expect(BadgeDetails() == BadgeDetails(jiraProject: false, jiraTicket: true, mergeRequest: true, diff: true))

        let trimmed = BadgeDetails(jiraProject: false, jiraTicket: true, mergeRequest: false, diff: true)
        InterfaceSettings.saveBadgeDetails(trimmed, defaults: defaults)
        #expect(InterfaceSettings.badgeDetails(defaults: defaults) == trimmed)

        let flipped = BadgeDetails(jiraProject: true, jiraTicket: false, mergeRequest: true, diff: false)
        InterfaceSettings.saveBadgeDetails(flipped, defaults: defaults)
        #expect(InterfaceSettings.badgeDetails(defaults: defaults) == flipped)
    }

    /// The marks take the row's ink until someone asks for the vendors' colours: a key never written
    /// reads as off, unlike the details beside it.
    @Test func brandColoursDefaultOffAndRoundTripWithoutTouchingTheDetails() {
        let defaults = ScratchDefaults.make()
        #expect(!InterfaceSettings.badgeDetails(defaults: defaults).brandColours)

        let coloured = BadgeDetails(jiraTicket: false, brandColours: true)
        InterfaceSettings.saveBadgeDetails(coloured, defaults: defaults)
        #expect(InterfaceSettings.badgeDetails(defaults: defaults) == coloured)

        InterfaceSettings.saveBadgeDetails(BadgeDetails(jiraTicket: false), defaults: defaults)
        #expect(InterfaceSettings.badgeDetails(defaults: defaults) == BadgeDetails(jiraTicket: false))
    }

    @Test func interfaceSizeDefaultsToStandardAndRoundTrips() {
        let defaults = ScratchDefaults.make()
        #expect(InterfaceSettings.interfaceSize(defaults: defaults) == .standard)
        for size in InterfaceSize.allCases {
            InterfaceSettings.saveInterfaceSize(size, defaults: defaults)
            #expect(InterfaceSettings.interfaceSize(defaults: defaults) == size)
        }
    }

    /// A value from a later version, or a hand-edited plist, reads as Default rather than failing.
    @Test func anUnknownInterfaceSizeReadsAsStandard() {
        let defaults = ScratchDefaults.make()
        defaults.set("gigantic", forKey: "interfaceSize")
        #expect(InterfaceSettings.interfaceSize(defaults: defaults) == .standard)
    }

    @Test func interfaceSizesStepInOrderAndStopAtTheEnds() {
        #expect(InterfaceSize.allCases == [.standard, .large, .extraLarge])
        #expect(InterfaceSize.standard.bigger == .large)
        #expect(InterfaceSize.large.bigger == .extraLarge)
        #expect(InterfaceSize.extraLarge.bigger == nil)
        #expect(InterfaceSize.extraLarge.smaller == .large)
        #expect(InterfaceSize.standard.smaller == nil)
        #expect(InterfaceSize.allCases.map(\.title) == ["Actual Size", "Large", "Extra Large"])
    }

    /// A count someone switched on, or kept on by saving any other badge setting before the default changed, stays on.
    @Test func aWrittenProjectCountIsKept() {
        let defaults = ScratchDefaults.make()
        InterfaceSettings.saveBadgeDetails(BadgeDetails(jiraProject: true), defaults: defaults)
        #expect(InterfaceSettings.badgeDetails(defaults: defaults).jiraProject)
        InterfaceSettings.saveBadgeDetails(BadgeDetails(jiraProject: false), defaults: defaults)
        #expect(!InterfaceSettings.badgeDetails(defaults: defaults).jiraProject)
    }
}
