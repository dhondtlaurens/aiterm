import Testing
import Foundation
@testable import AiTermCore
@testable import AiTermTestSupport

/// Whether a worker's last message asks a question, and the question itself.
@Suite(.blocking) struct WorkerTurnTests {
    @Test func aLastLineEndingInAQuestionMarkAsks() {
        #expect(WorkerTurn.endsWithQuestion("Done.\n\nShould I also bump eslint?"))
        #expect(WorkerTurn.endsWithQuestion("**Ready?**  "), "markdown emphasis and trailing spaces are stripped")
        #expect(WorkerTurn.endsWithQuestion("Shall I commit it?\n\n\n"), "the last line that says something")
        #expect(!WorkerTurn.endsWithQuestion("Ran the tests. All green."))
        #expect(!WorkerTurn.endsWithQuestion("Why did it fail? The lockfile was stale. Fixed."), "a question earlier is answered")
        #expect(!WorkerTurn.endsWithQuestion(nil))
        #expect(!WorkerTurn.endsWithQuestion(""))
    }

    @Test func theQuestionIsTheLastParagraphCutToThreeHundredCharacters() {
        #expect(WorkerTurn.question("Done.\n\nShould I also bump eslint?") == "Should I also bump eslint?")
        #expect(WorkerTurn.question("Done.\n\n  \nShould I commit it,\nor leave it staged?\n") == "Should I commit it,\nor leave it staged?")
        let long = String(repeating: "word ", count: 99) + "ready?"
        #expect(long.count > 490)
        #expect(WorkerTurn.question("Intro.\n\n" + long).count == WorkerTurn.questionLimit)
        #expect(WorkerTurn.questionLimit == 300)
    }

    @Test func aQuestionWithAnswerOptionsStillAsksWhenItsFinalLineHasNoQuestionMark() {
        let message = "No files, tests or commits changed.\n\nShould I add runChanged(id), or leave that to P7?\n- Add it here.\n- Leave it to P7."
        #expect(WorkerTurn.endsWithQuestion(message))
        #expect(WorkerTurn.question(message).contains("Should I add runChanged(id)"))
        #expect(!WorkerTurn.endsWithQuestion("Why did it fail?\nThe lockfile was stale. Fixed it and all tests pass."))
    }

    @Test(arguments: [
        "Read the review. Item 4 requires a change outside the authorized scope.\n\nMay I add that initialization call, keeping its implementation in `AppController+Operators.swift`? Your scope rule explicitly requires me to stop before editing another file.\n\nNo files changed, tests run, or new commit made. HEAD remains `76c4896`.",
        "Blocked by another out-of-scope hook gap.\n\nMay I add `runChanged(id)` after the end is saved, or should P7 supply it? Your scope rule requires me to stop before editing this file.\n\nOnly regression tests have changed; no implementation changes or new commit. HEAD remains `76c4896`. The targeted test run is still building; its latest output is:\n\n```text\n[11 / 11] AiTermCoreTests-product\n```",
        "Stopped at a spec question, as instructed. No files changed or commits made.\n\nShould `read_task diff` on a closed task show:\n\n- **The whole task diff** (recommended)\n- **Only the accepted commit’s patch**\n\nThe record currently preserves neither the base branch nor stacked-parent information needed for the whole diff.\n\n`scripts/test.sh` is still running. Latest output tail:\n\n```text\ntest selector guard passed\n```",
        "**Question:** Is that what the person wants, or should a waiting reason show while the pass is open? Either way, that’s a change in P4’s board code.",
    ])
    func scopeQuestionsRemainPendingThroughTrailingStatus(_ message: String) {
        #expect(WorkerTurn.endsWithQuestion(message))
        let question = WorkerTurn.question(message)
        #expect(question.contains("May I") || question.contains("Should `read_task diff`") || question.contains("Question:"))
        #expect(!question.contains("HEAD remains") && !question.contains("test selector guard passed"))
    }

    /// One worker's last message of the shared table (H3), which `RunStatusTests` reads too: whether the scan says it asks,
    /// and the question it reads, when the row names one.
    struct LastMessage: Decodable, CustomTestStringConvertible {
        var name: String, message: String, asks: Bool, question: String?
        var testDescription: String { name }

        static let table: [LastMessage] = {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/worker-last-messages.json")
            return (try? JSONDecoder().decode([LastMessage].self, from: Data(contentsOf: file))) ?? []
        }()
    }

    @Test func theSharedTableHasItsRows() { #expect(LastMessage.table.count == 5) }

    @Test(arguments: LastMessage.table)
    func eachLastMessageOfTheSharedTableAsksOrNot(_ row: LastMessage) {
        #expect(WorkerTurn.endsWithQuestion(row.message) == row.asks)
        if let question = row.question { #expect(WorkerTurn.question(row.message) == question) }
    }

    @Test func aHistoricalQuestionFollowedByWorkIsNotPending() {
        #expect(!WorkerTurn.endsWithQuestion("Why did the tests fail?\n\nThe lockfile was stale. Fixed it and all tests pass."))
        #expect(!WorkerTurn.endsWithQuestion("Should the cache be cleared?\n\nThe existing invalidation already covers it. Committed the fix."))
    }

    @Test func actionableQuestionFollowedByExplanationInFinalParagraphIsDetected() {
        let paragraph = """
        Should I play `13. Configure` (production) for all six sites in pipeline 90412? `14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own, and I'll check each production host afterwards.
        """
        let message = """
        MR !42 (merge `a1b2c3d`) is deployed and checked on acc for all six sites. Production is next and needs your approval.

        | Site | Dev | Acc deploy | 13. Configure (prd) |
        |---|---|---|---|
        | Northwind | passed | passed | waiting |

        All three pipeline watchers have finished and no processes are running.

        \(paragraph)
        """
        #expect(WorkerTurn.endsWithQuestion(message))
        #expect(WorkerTurn.classify(message) == .question(paragraph))
        #expect(WorkerTurn.question(message) == paragraph)
        #expect(WorkerTurn.suspectedQuestion(message) == nil)
    }

    @Test(arguments: [
        // Markdown emphasis and inline code around actionable question + explanation
        "**Should I play `13. Configure` (production) for all six sites in pipeline 90412?** `14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own, and I'll check each production host afterwards.",
        // Multiline explanation within the final paragraph
        "Should I play `13. Configure` (production) for all six sites\nin pipeline 90412?\n`14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own,\nand I'll check each production host afterwards.",
        // Trailing punctuation / parenthetical explanation after the question mark
        "Should I play `13. Configure` (production) for all six sites in pipeline 90412? (If yes, `14. Tag`, `15. Deploy` and `16. Clear cache` run automatically.)",
        // Closing wrapper / trailing punctuation directly on the question
        "All six acc hosts passed.\n\n(Should I play `13. Configure` for production?)",
        "All six acc hosts passed.\n\n**Should I play `13. Configure` for production?!**",
        // Actionable question with lead-in clause and follow-up sentence
        "Before I continue, may I update `AppController.swift`? The fix needs the callback registered there.",
        // Actionable approval questions mentioning prerequisite status or determiner "No"/"Nothing"
        "Should I merge !42? All tests pass and the review threads are resolved.",
        "Should I deploy to production now? The MR is merged and acc is verified.",
        "Should I deploy to production? All tests passed. I’m waiting for your approval.",
        "Should I open the merge request? I pushed the branch and the pipeline is green.",
        "Should I deploy to production now? I merged !42 and acc is verified.",
        "Should I deploy to production? I merged the change and verified staging. I’m waiting for your approval.",
        "May I merge it? I fixed the two review comments.",
        "Should I deploy to production? I used the same configuration as staging. I’m waiting for your approval.",
        "Can you approve the production deploy? All tests passed.",
        "Could you approve the production deployment? All tests passed. I’m waiting for your approval.",
        "Is it fine to merge !42? All tests pass.",
        "Shall I commit this? Nothing has been pushed yet.",
        "May I update `App.swift`? No other file needs a change.",
        "Should I merge? No files will be deleted.",
        // Questions with answer choices mentioning git actions like merged/pushed
        "How should I proceed?\n\n- Revert the merged commit\n- Fix forward",
        "Which one do you want?\n\n1. Squash into one commit\n2. Keep the commits as pushed",
        "What next?\n- Revert the merged commit\n- Fix forward",
        "Should I squash the commits?\n\n- Squash them\n- Keep them as pushed",
        // Questions ending with bare URLs (plain and emphasized Markdown)
        "Should I merge https://git.example.com/app/-/merge_requests/42?",
        "**Should I merge https://git.example.com/app/-/merge_requests/42?**",
        "_Shall I close https://example.com/issues/7?_",
        "**May I merge https://git.example.com/app/-/merge_requests/42?** The pipeline is green.",
        "Shall I close https://example.com/issues/7?",
        "Two questions:\n\n1. Should I merge https://git.example.com/app/-/merge_requests/42?\n2. Shall I close https://example.com/issues/7?",
        "Read the review. Item 4 requires a change outside the authorized scope.\n\nMay I edit https://example.com/a.swift? Your scope rule requires me to stop.\n\nNo files changed.",
        // List-style questions (numbered and bulleted, with or without blank lines)
        "Two questions:\n\n1. Should I bump eslint?\n2. Should I drop Node 18?",
        "Two questions:\n1. Should I bump eslint?\n2. Should I drop Node 18?",
        "Done with the port.\n\n- Should I also delete the old module?",
        "Checks passed.\n\n- Should I deploy to production? The rollout takes five minutes.",
        // Typographic curly quotes and non-ASCII characters (UTF-8 offset safety)
        "Which name do we keep, “Configure” or “Deploy”?",
        "Use “blue”?",
        "I plan to keep the old endpoint and redirect it. Make sense?",
        // Explicit Question: marker remains authoritative with explanation and trailing status
        "Question: Should I play \"13. Configure\" (production) in pipeline 90412? \"14. Tag\" runs automatically.\n\nNo processes are running.",
        "### Question: Should retries stay capped at 3?\n- Keep 3\n- Raise to 5",
    ])
    func actionableQuestionsWithMarkdownMultilineExplanationsAndTrailingPunctuationAsk(_ message: String) {
        #expect(WorkerTurn.endsWithQuestion(message))
        #expect(WorkerTurn.suspectedQuestion(message) == nil)
    }

    @Test(arguments: [
        // Historical questions followed by completed work
        "Should I deploy to staging?\n\nAlready deployed and verified. Committed 4f2a91c.",
        // Self-answered question inside the final paragraph (including curly quotes, spaced dashes, and self-decided choices)
        "Should the cache be cleared? Yes, I already invalidated it and committed the fix.",
        "Should I merge it? Yes — I merged it and verified the result.",
        "Should I keep “Legacy”? No, the importer no longer reads it.",
        "Should I use a mutex or an actor? I went with an actor, it is simpler.",
        "Should we cache this? I decided against it, because the endpoint is fast enough.",
        "Why did CI fail? The lockfile was stale. Fixed it and all tests pass.",
        "Why did CI fail?\n\n- Fixed the stale lockfile.\n- All tests passed.",
        "Why did CI fail?\n- Fixed the stale lockfile.\n- All tests passed.",
        "What changed? The timeout increased from 30s to 60s.",
        "How does it work? The middleware caches tokens for 5 minutes.",
        // Quoted text, mixed blockquotes, indented code blocks, and inline code Question: examples
        "> Should I play `13. Configure` (production) for all six sites in pipeline 90412?",
        "> Question: Should I play 13. Configure?",
        "The previous prompt was:\n> Should I deploy?",
        "`Question: Should I deploy?`",
        "Verified the prompt template:\n\n    Question: Deploy now?\n\nNo files changed.",
        "\"Question: Should I play 13. Configure?\"",
        "The doc asks: \"Should I play `13. Configure`?\" and notes it is optional.",
        // Fenced code blocks
        "Verified the prompt template:\n\n```markdown\nShould I play `13. Configure` (production)?\n```",
        "Logged example:\n\n```text\nQuestion: Should I deploy?\n```",
        // Inline code and URL query strings
        "Checked `shouldDeploy?` and `value?.name` in `config.ts`. Both match the schema.",
        "Visited https://example.com/jobs?brand=northwind and confirmed HTTP 200.",
        // Rhetorical questions
        "Who knew the cache key was case-sensitive? Fixed the lookup and all tests pass.",
        "What could go wrong? Nothing now that the guard is in place.",
        "Isn't that cleaner?",
        // Completed work and ordinary sign-offs
        "All six sites deployed and verified. Production is live.",
        "The export now handles empty rows. Let me know if you want a different date format.",
    ])
    func historicalQuotedRhetoricalAndCompletedMessagesDoNotAsk(_ message: String) {
        #expect(!WorkerTurn.endsWithQuestion(message))
        #expect(WorkerTurn.classify(message) == .none)
    }

    @Test(arguments: [
        "All six acc hosts passed.\n\nProduction is next and needs your approval before I play `13. Configure`.",
        "All tests passed. Production is awaiting your approval.",
        "All six acc hosts passed.\n\nPlease confirm whether to trigger production for all six sites.",
        "All six acc hosts passed.\n\nWhat about the legacy staging host? It still points to the previous release.",
        "Should I play `13. Configure` (production) for all six sites?\n\n`14. Tag`, `15. Deploy` and `16. Clear cache` then run on their own.",
        "Should I deploy to production? First, configure runs for all six sites. Second, tagging runs automatically. Third, deploy updates each service. Fourth, cache clear runs at the end.",
        "Should I deploy to production? I kept the previous release for rollback.",
        "May I merge !42? I skipped the flaky browser test.",
        "Should I run the migration on production? I used the acc dump to test it.",
        "Should I deploy to production? I already merged the MR and verified acc.",
        "Should I merge !42? Already approved by two reviewers.",
        "Which approach do you want?\n- Keep the old endpoint\n- Redirect it\n\nI recommend the redirect, it is simpler.",
        "Which approach do you want?\n\n- Keep the old endpoint\n- Redirect it\n\nI recommend the redirect, it is simpler.",
        "May I run this on production?\n\n```bash\n./deploy.sh\n```",
    ])
    func uncertainQuestionSignalsSurfaceAsSuspectedWithoutImplyingAQuestion(_ message: String) {
        #expect(!WorkerTurn.endsWithQuestion(message))
        #expect(WorkerTurn.suspectedQuestion(message) != nil)
        if case .suspected(let excerpt) = WorkerTurn.classify(message) {
            #expect(!excerpt.isEmpty)
        } else {
            Issue.record("Expected .suspected classification for uncertain message.")
        }
    }

}
