import Testing
import Foundation
@testable import AiTermCore

/// Each agent's support tier (`Harness.support`), what is derived from it, and the runtime capability
/// manifest (`compat/capabilities.json`).
@Suite struct SupportTierTests {
    static let manifestURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("compat/capabilities.json")

    /// Antigravity is full since its delivery check passed (1.5.18); PI's screen is not read.
    @Test func claudeCodexAndAntigravityAreFullAndPiIsBasic() {
        #expect(Harness.claude.support == .full)
        #expect(Harness.codex.support == .full)
        #expect(Harness.agy.support == .full)
        #expect(Harness.pi.support == .basic)
        #expect(AgentKind.fullSupport == [.claude, .codex, .agy])
    }

    /// Workers and the Operator's skills follow the tier, never a list of their own. The delivery check
    /// covers every agent that is full, or on its way: a pass is what makes one full.
    @Test func theFullTierListsAreDerivedFromIt() {
        #expect(AgentCommand.workerAgents == AgentKind.fullSupport)
        #expect(DeliveryCheck.agents == [.claude, .codex, .agy])
        #expect(Set(AgentKind.fullSupport).isSubset(of: DeliveryCheck.agents))
    }

    /// The compiled unbundled fallback agrees with `compat/capabilities.json` on every runtime fact.
    @Test func theCompiledFallbackAgreesWithTheCapabilityManifest() throws {
        let data = try Data(contentsOf: Self.manifestURL)
        let manifest = try #require(CapabilitiesManifest.decode(data))
        for agent in AgentKind.allCases {
            #expect(manifest.supportTier(for: agent) == CapabilitiesManifest.fallback.supportTier(for: agent),
                    "\(agent.rawValue)'s support tier differs from compat/capabilities.json")
            #expect(manifest.messagingChecked(for: agent) == CapabilitiesManifest.fallback.messagingChecked(for: agent),
                    "\(agent.rawValue)'s messagingChecked differs from compat/capabilities.json")
            #expect(manifest.supportsOperator(for: agent) == CapabilitiesManifest.fallback.supportsOperator(for: agent),
                    "\(agent.rawValue)'s supportsOperator differs from compat/capabilities.json")
            #expect(manifest.supportsUsageResets(for: agent) == CapabilitiesManifest.fallback.supportsUsageResets(for: agent),
                    "\(agent.rawValue)'s supportsUsageResets differs from compat/capabilities.json")
            #expect(manifest.supportsWorkerReply(for: agent) == CapabilitiesManifest.fallback.supportsWorkerReply(for: agent),
                    "\(agent.rawValue)'s supportsWorkerReply differs from compat/capabilities.json")
            #expect(manifest.supportsErrorState(for: agent) == CapabilitiesManifest.fallback.supportsErrorState(for: agent),
                    "\(agent.rawValue)'s supportsErrorState differs from compat/capabilities.json")
        }
        #expect(Set(DeliveryCheck.agents) == Set(AgentKind.allCases.filter { manifest.messagingChecked(for: $0) }))
    }

    /// Valid bundled manifest governs runtime support; missing in `.app` or malformed anywhere fails closed;
    /// missing outside a `.app` bundle uses the test-pinned fallback.
    @Test func bundledManifestLoadingFollowsFailClosedAndUnbundledFallbackPolicy() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("aiterm-manifest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let appBundle = scratch.appendingPathComponent("AiTerm.app")
        let appResources = appBundle.appendingPathComponent("Contents/Resources")
        let compatDir = appResources.appendingPathComponent("compat")
        try FileManager.default.createDirectory(at: compatDir, withIntermediateDirectories: true)

        // Missing inside `.app` fails closed.
        let missingInApp = CapabilitiesManifest.bundled(resourceURL: appResources, bundleURL: appBundle)
        #expect(missingInApp == .empty)
        for agent in AgentKind.allCases {
            #expect(missingInApp.supportTier(for: agent) == .basic)
            #expect(!missingInApp.messagingChecked(for: agent))
        }

        // Missing outside `.app` (e.g. `swift test` / `swift run`) uses `.fallback`.
        let unbundled = scratch.appendingPathComponent("xctest")
        #expect(CapabilitiesManifest.bundled(resourceURL: appResources, bundleURL: unbundled) == .fallback)

        // Valid bundled manifest is decoded and used.
        let repoData = try Data(contentsOf: Self.manifestURL)
        let target = compatDir.appendingPathComponent("capabilities.json")
        try repoData.write(to: target)
        let loaded = CapabilitiesManifest.bundled(resourceURL: appResources, bundleURL: appBundle)
        #expect(loaded.supportTier(for: .claude) == .full)
        #expect(loaded.supportTier(for: .pi) == .basic)
        #expect(loaded.supportsUsageResets(for: .codex))
        #expect(!loaded.supportsUsageResets(for: .claude))
        #expect(loaded.supportsOperator(for: .claude))
        #expect(loaded.supportsOperator(for: .codex))
        #expect(!loaded.supportsOperator(for: .agy))
        #expect(!loaded.supportsOperator(for: .pi))

        // Malformed manifest fails closed both inside and outside `.app`.
        try Data("{not json".utf8).write(to: target)
        #expect(CapabilitiesManifest.bundled(resourceURL: appResources, bundleURL: appBundle) == .empty)
        #expect(CapabilitiesManifest.bundled(resourceURL: appResources, bundleURL: unbundled) == .empty)
        #expect(CapabilitiesManifest.decode(Data(#"{"capabilities":{"claude":{}}}"#.utf8)) == nil)
    }
}
