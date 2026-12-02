import Testing
@testable import PinchKit

@Suite struct NoticeTests {
    @Test func messagesStayLongEnoughToRead() {
        func secs(_ n: Notice) -> Double { Notice.lifetime(for: n) }
        #expect(secs(.success("Copied")) == 1.5)
        #expect(secs(.problem("No text found")) == 3.0)
        #expect(abs(secs(.success(String(repeating: "x", count: 40))) - 2.2) < 0.01)
        #expect(abs(secs(.problem(String(repeating: "x", count: 500))) - 3.9) < 0.01)
        #expect(secs(.busy("Saving…")) == 15)
        #expect(secs(.reading) == 15)
    }

    @Test func shorteningNeverSplitsACharacter() {
        let flag = "🇿🇦"
        let cut = Notice.problem(String(repeating: "a", count: 69) + flag + "tail").shortened
        #expect(cut == String(repeating: "a", count: 69) + flag + "…")
    }

    @Test func aHeldProblemIsOnlyReplacedByAnotherProblem() {
        #expect(!Notice.success("Copied").supersedes(.problem("Couldn't copy")))
        #expect(Notice.problem("Again").supersedes(.problem("Couldn't copy")))
        #expect(Notice.success("Copied").supersedes(.busy("Saving…")))
    }

    @Test func menuTextSwapsHideForShow() {
        #expect(Action.togglePins.menuText(pinsHidden: true) == "Show Pins")
        #expect(Action.togglePins.menuText(pinsHidden: false) == "Hide Pins")
        #expect(Action.allCases.count == 10)
    }
}
