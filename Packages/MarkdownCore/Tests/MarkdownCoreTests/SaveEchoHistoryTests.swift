import Foundation
import Testing
@testable import MarkdownCore

struct SaveEchoHistoryTests {
    @Test func olderAutosaveEchoIsStale() {
        let t0 = Date(timeIntervalSinceReferenceDate: 100)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        history.recordSaved("B\n", at: t0.addingTimeInterval(5))
        history.recordSaved("C\n", at: t0.addingTimeInterval(10))
        #expect(history.isStaleEcho("B\n", now: t0.addingTimeInterval(15)))
        #expect(history.isStaleEcho("A\n", now: t0.addingTimeInterval(15)))
    }

    @Test func latestSaveIsNotAnEcho() {
        let t0 = Date(timeIntervalSinceReferenceDate: 200)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        history.recordSaved("B\n", at: t0.addingTimeInterval(1))
        #expect(!history.isStaleEcho("B\n", now: t0.addingTimeInterval(2)))
    }

    @Test func neverSavedTextIsNotAnEcho() {
        let t0 = Date(timeIntervalSinceReferenceDate: 300)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        history.recordSaved("B\n", at: t0.addingTimeInterval(1))
        #expect(!history.isStaleEcho("vscode\n", now: t0.addingTimeInterval(2)))
    }

    @Test func echoOutsideTheWindowIsNotStale() {
        let t0 = Date(timeIntervalSinceReferenceDate: 400)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        history.recordSaved("B\n", at: t0.addingTimeInterval(1))
        history.recordSaved("C\n", at: t0.addingTimeInterval(2))
        #expect(!history.isStaleEcho("A\n", now: t0.addingTimeInterval(200)))
    }

    @Test func singleSaveIsNeverAnEcho() {
        let t0 = Date(timeIntervalSinceReferenceDate: 500)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        #expect(!history.isStaleEcho("A\n", now: t0.addingTimeInterval(1)))
        #expect(!history.isStaleEcho("B\n", now: t0.addingTimeInterval(1)))
    }

    /// A long session autosaves often; the revision a slow sync replays must
    /// still be recognised after many later saves.
    @Test func manyLaterSavesDoNotForgetAnOlderRevision() {
        let t0 = Date(timeIntervalSinceReferenceDate: 600)
        var history = SaveEchoHistory()
        history.recordSaved("A\n", at: t0)
        for i in 1...100 { history.recordSaved("edit \(i)\n", at: t0.addingTimeInterval(Double(i) * 0.5)) }
        #expect(history.isStaleEcho("A\n", now: t0.addingTimeInterval(55)))
    }
}
