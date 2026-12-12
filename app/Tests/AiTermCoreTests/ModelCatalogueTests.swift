import AiTermTestSupport
import Foundation
import Synchronization
import Testing
@testable import AiTermCore

@Suite struct ModelCatalogueTests {
    private static let piTable = "provider model context max-out thinking images\nopenai model-x 128k 16k yes no\n"

    @Test func codexReadsAndInvalidatesOnlyTheSelectedProfilesCache() throws {
        let home = try ScratchFolder.make("aiterm-profile-")
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ profile: String, _ model: String) throws {
            let folder = home.appendingPathComponent(profile)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"models":[{"slug":"\#(model)"}]}"#.utf8)
                .write(to: folder.appendingPathComponent("models_cache.json"), options: .atomic)
        }
        try write(".codex", "other")
        try write("My Profile", "first")
        let config = HarnessConfig(codex: CodexConfig("~/My Profile"))
        let catalogue = ModelCatalogue(home: home, runner: .nothingInstalled, config: config)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["first"])
        try write("My Profile", "replacement")
        #expect(try catalogue.models(for: .codex).map(\.id) == ["replacement"])
    }

    @Test func aSymlinkedModelConfigurationIsStampedThroughItsTarget() throws {
        let home = try ScratchFolder.make("aiterm-catalogue-link-")
        let target = home.appendingPathComponent("shared.json")
        let cache = home.appendingPathComponent(".codex/models_cache.json")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"models":[{"slug":"gpt-first"}]}"#.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: target)
        let catalogue = ModelCatalogue(home: home, runner: .nothingInstalled)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-first"])
        let defaultStamp = FileStamps([cache.path])
        try Data(#"{"models":[{"slug":"gpt-second"}]}"#.utf8).write(to: target, options: .atomic)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-second"])
        #expect(defaultStamp.areCurrent, "the git and persistence default still stamps the link itself")
    }

    /// A PI that lists `piTable`, or fails as told, and counts its launches. `/usr/bin/true` is
    /// where it is found: a real file, so its stamp is a real one.
    private func pi(_ launches: Launches, failing: Bool = false) -> HarnessCommandRunner {
        HarnessCommandRunner(locate: { $0 == "pi" ? "/usr/bin/true" : nil }, run: { _, arguments, _, _ in
            #expect(arguments == ["--offline", "--list-models"])
            launches.count()
            return launches.failing ? ProcessOutput(status: 1, stdout: "", stderr: "Loading…\nNo API key for openai\n", timedOut: false)
                : ProcessOutput(status: 0, stdout: Self.piTable, stderr: "", timedOut: false)
        })
    }

    /// Each sheet opening and each agent switch used to launch PI. Now a list read stands while
    /// PI's sign-ins, its custom models and the CLI itself are unchanged.
    @Test func piIsLaunchedOnceUntilItsConfigurationChanges() throws {
        let home = try ScratchFolder.make("aiterm-catalogue-")
        defer { try? FileManager.default.removeItem(at: home) }
        let launches = Launches()
        let catalogue = ModelCatalogue(home: home, runner: pi(launches))

        for _ in 0..<3 { #expect(try catalogue.models(for: .pi).map(\.id) == ["openai/model-x"]) }
        _ = try catalogue.models(for: .claude)
        #expect(launches.value == 1)

        let agent = home.appendingPathComponent(".pi/agent")
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: agent.appendingPathComponent("auth.json"))
        _ = try catalogue.models(for: .pi)
        #expect(launches.value == 2, "a sign-in changes what PI lists")
        _ = try catalogue.models(for: .pi)
        #expect(launches.value == 2)

        _ = catalogue.read(.pi, refreshing: true)
        #expect(launches.value == 3, "Settings' probe checks that PI still launches")
    }

    /// PI's failure is said, not swallowed into an empty list: the sheet shows it in place of the
    /// models. Once a list has been read, a failed read again offers that one, marked stale.
    @Test func aFailedPiReadSaysWhyAndIsNeverKept() throws {
        let home = try ScratchFolder.make("aiterm-catalogue-")
        defer { try? FileManager.default.removeItem(at: home) }
        let launches = Launches(failing: true)
        let catalogue = ModelCatalogue(home: home, runner: pi(launches))

        #expect(throws: ModelListError.failed(.pi, 1, "Loading…\nNo API key for openai")) { try catalogue.models(for: .pi) }
        #expect(catalogue.read(.pi) == ModelCatalogue.Reading(models: [], failure: .failed(.pi, 1, "Loading…\nNo API key for openai")))
        #expect(launches.value == 2, "a failure is not an answer to keep")
        #expect(ModelListError.failed(.pi, 1, "Loading…\nNo API key for openai\n").localizedDescription
                == "The PI model catalogue is unavailable: No API key for openai")
        #expect(ModelListError.unavailable(.pi).localizedDescription == "PI couldn’t be launched.")

        launches.failing = false
        let listed = try catalogue.models(for: .pi)
        launches.failing = true
        let reading = catalogue.read(.pi, refreshing: true)
        #expect(reading.models == listed && reading.stale)
        #expect(reading.explanation == "The PI model catalogue couldn’t be refreshed.")
        #expect(try catalogue.models(for: .pi) == listed, "unchanged files: the list read stands")
    }

    /// What `pi --offline --list-models` really prints with no provider signed in: status 0, and
    /// a sentence where the table would be. That is an empty list — the sheet and Settings then
    /// say to run /login — and it is kept like any list read, not launched again on every opening.
    static let piSignedOut = """
        No models available. Use /login to log into a provider via OAuth or API key. See:
          /opt/homebrew/lib/node_modules/@earendil-works/pi-coding-agent/docs/providers.md
          /opt/homebrew/lib/node_modules/@earendil-works/pi-coding-agent/docs/models.md

        """

    @Test func aSignedOutPiListsNoModelsAndIsKept() async throws {
        #expect(try PiModelCatalog.parse(Self.piSignedOut).isEmpty)

        let home = try ScratchFolder.make("aiterm-catalogue-")
        defer { try? FileManager.default.removeItem(at: home) }
        let launches = Launches()
        let runner = HarnessCommandRunner(locate: { _ in "/usr/bin/true" }, run: { _, _, _, _ in
            launches.count()
            return ProcessOutput(status: 0, stdout: Self.piSignedOut, stderr: "", timedOut: false)
        })
        let catalogue = ModelCatalogue(home: home, runner: runner)
        #expect(catalogue.read(.pi) == ModelCatalogue.Reading(models: []))
        #expect(try catalogue.models(for: .pi).isEmpty)
        #expect(launches.value == 1)

        let service = HarnessService(home: home, endpoint: .fixture, clientRuntime: .fixture, runner: runner, catalogue: catalogue,
                                     resources: HarnessResources([:], installationAllowed: false, unavailableReason: "Not in a test."))
        let card = await service.probe(.pi)
        #expect(card.checks.first { $0.id == .models }?.explanation == AgentKind.pi.harness.noModelsExplanation)
    }

    /// A missing CLI is a failure like a failed launch, and launches nothing.
    @Test func aMissingPiIsUnavailable() {
        let catalogue = ModelCatalogue(home: FileManager.default.temporaryDirectory, runner: .nothingInstalled)
        #expect(catalogue.read(.pi) == ModelCatalogue.Reading(models: [], failure: .unavailable(.pi)))
    }

    /// A file catalogue is read once and then stands until one of its files changes: a file that
    /// appears is a change like any other; rewritten in place with its size and date kept, the
    /// cached list still answers; given a new date, the file is read again.
    @Test func aFileCatalogueStandsUntilAFileChanges() throws {
        let home = try ScratchFolder.make("aiterm-catalogue-")
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appendingPathComponent(".codex/models_cache.json")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        let catalogue = ModelCatalogue(home: home, runner: .nothingInstalled)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-5.6"])

        let dated = Date(timeIntervalSince1970: 1_800_000_000)
        try Data(#"{"models":[{"slug":"gpt-a"}]}"#.utf8).write(to: cache)
        try FileManager.default.setAttributes([.modificationDate: dated], ofItemAtPath: cache.path)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-a"])

        let handle = try FileHandle(forWritingTo: cache)
        try handle.write(contentsOf: Data(#"{"models":[{"slug":"gpt-b"}]}"#.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: dated], ofItemAtPath: cache.path)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-a"], "nothing a stat sees has changed")

        try FileManager.default.setAttributes([.modificationDate: dated.addingTimeInterval(1)], ofItemAtPath: cache.path)
        #expect(try catalogue.models(for: .codex).map(\.id) == ["gpt-b"])
    }
}

private final class Launches: Sendable {
    private let launched = Mutex(0)
    private let fails: Mutex<Bool>

    init(failing: Bool = false) { fails = Mutex(failing) }

    var value: Int { launched.withLock { $0 } }
    var failing: Bool {
        get { fails.withLock { $0 } }
        set { fails.withLock { $0 = newValue } }
    }

    func count() { launched.withLock { $0 += 1 } }
}
