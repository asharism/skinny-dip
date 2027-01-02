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

    /// [old spelling A, newer B] still rejects the older exact A without
    /// swallowing a canonically equivalent A' that was never saved.
    @Test(arguments: [false, true])
    func canonicalSpellingRequiresExactUTF16Echo(decomposedFirst: Bool) {
        let decomposed = "cat one ce\u{301} cat"
        let precomposed = "cat one c\u{e9} cat"
        #expect(decomposed == precomposed)
        #expect(Array(decomposed.utf16) != Array(precomposed.utf16))
        let original = decomposedFirst ? decomposed : precomposed
        let neverSaved = decomposedFirst ? precomposed : decomposed
        let newer = original + "!"
        let t0 = Date(timeIntervalSinceReferenceDate: 350)
        var history = SaveEchoHistory()
        // Exact byte trace: recordSaved(A); recordSaved(B); lookup A is an old
        // exact replay; lookup A' cannot match A or B and is a real reload.
        history.recordSaved(original, at: t0)
        history.recordSaved(newer, at: t0.addingTimeInterval(5))
        #expect(history.isStaleEcho(original, now: t0.addingTimeInterval(10)))
        #expect(!history.isStaleEcho(neverSaved, now: t0.addingTimeInterval(10)))
        #expect(!history.isStaleEcho(neverSaved, now: t0.addingTimeInterval(200)))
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
