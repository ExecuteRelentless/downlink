import Foundation
import Testing
import DownlinkKit

@Suite struct TransferActionsTests {
    let rows: [TransferRow] = [
        TransferRow(id: "down", name: "Down", state: .downloading),
        TransferRow(id: "wait", name: "Wait", state: .queued),
        TransferRow(id: "held", name: "Held", state: .paused),
        TransferRow(id: "bad", name: "Bad", state: .failed, magnet: "magnet:?xt=urn:btih:bad"),
        TransferRow(id: "lost", name: "Lost", state: .failed),
        TransferRow(id: "seed", name: "Seed", state: .seeding),
        TransferRow(id: "done", name: "Done", state: .finished),
        TransferRow(id: "gone", name: "Gone", state: .missing),
        TransferRow(id: "busy", name: "Busy", state: .unknown),
    ]

    func plan(_ action: TransferAction, keepSharing: Bool = false) -> [EngineCall] {
        TransferActions.plan(action, rows: rows, keepSharing: keepSharing)
    }

    @Test func pauseAllAlsoStopsSharing() {
        #expect(plan(.pause) == [
            .control(id: "down", .pause), .control(id: "wait", .pause), .control(id: "seed", .stopSeed),
        ])
    }

    @Test func resumeAllNeverStartsSharing() {
        let calls = plan(.resume)
        #expect(calls == [
            .control(id: "held", .resume),
            .control(id: "bad", .remove), .add(magnet: "magnet:?xt=urn:btih:bad", seedTime: "1s"),
        ])
        #expect(!calls.contains { if case .control(_, .startSeed) = $0 { true } else { false } })
        #expect(!calls.contains { if case .setSeedTime = $0 { true } else { false } })
    }

    @Test func retryIsRemoveThenAddAndFollowsKeepSharing() {
        #expect(plan(.retry) == [.control(id: "bad", .remove), .add(magnet: "magnet:?xt=urn:btih:bad", seedTime: "1s")])
        #expect(plan(.retry, keepSharing: true) == [.control(id: "bad", .remove), .add(magnet: "magnet:?xt=urn:btih:bad", seedTime: nil)])
    }

    @Test func shareClearsTheLimitBeforeStartingAndOnlyForFinishedItems() {
        #expect(plan(.share) == [.setSeedTime(id: "done", .never), .control(id: "done", .startSeed)])
    }

    @Test func stopSharingTouchesOnlySeeds() {
        #expect(plan(.stopSharing) == [.control(id: "seed", .stopSeed)])
    }

    @Test func removeAndDeleteApplyToEverything() {
        #expect(plan(.remove) == rows.map { .control(id: $0.id, .remove) })
        #expect(plan(.delete) == rows.map { .control(id: $0.id, .delete) })
    }

    @Test func anActionThatDoesNotApplyPlansNothing() {
        let done = [TransferRow(id: "done", name: "Done", state: .finished)]
        #expect(TransferActions.plan(.pause, rows: done, keepSharing: false).isEmpty)
        #expect(TransferActions.plan(.resume, rows: done, keepSharing: true).isEmpty)
        #expect(TransferActions.plan(.retry, rows: [], keepSharing: false).isEmpty)
    }
}

@Suite struct RemovePromptTests {
    func row(_ state: TransferState, _ name: String = "Sintel") -> TransferRow {
        TransferRow(id: name, name: name, state: state)
    }

    @Test func removingIdleItemsDoesNotAsk() {
        #expect(TransferActions.removePrompt(rows: [row(.finished), row(.paused, "B"), row(.failed, "C"), row(.missing, "D")], deleteFiles: false) == nil)
    }

    @Test func removingSomethingActiveAsks() {
        for state in [TransferState.downloading, .queued, .seeding] {
            #expect(TransferActions.removePrompt(rows: [row(state)], deleteFiles: false) == Prompt(
                title: "Remove \u{201C}Sintel\u{201D} from the list?",
                message: "It is still active. Files already downloaded stay on disk.",
                confirm: "Remove", destructive: false))
        }
        #expect(TransferActions.removePrompt(rows: [row(.finished), row(.downloading, "B"), row(.paused, "C")], deleteFiles: false) == Prompt(
            title: "Remove 3 transfers from the list?",
            message: "At least one is still active. Files already downloaded stay on disk.",
            confirm: "Remove", destructive: false))
    }

    @Test func deletingFilesAlwaysAsks() {
        #expect(TransferActions.removePrompt(rows: [row(.finished)], deleteFiles: true) == Prompt(
            title: "Delete the files for \u{201C}Sintel\u{201D}?",
            message: "They are deleted from disk, not moved to the Trash. This can't be undone.",
            confirm: "Delete Files", destructive: true))
        #expect(TransferActions.removePrompt(rows: [row(.paused), row(.finished, "B")], deleteFiles: true)?.title
            == "Delete the files for 2 transfers?")
    }

    @Test func nothingSelectedNothingToAsk() {
        #expect(TransferActions.removePrompt(rows: [], deleteFiles: true) == nil)
    }
}
