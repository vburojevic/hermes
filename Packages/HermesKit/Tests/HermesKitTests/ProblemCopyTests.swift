import Foundation
import Testing
@testable import HermesKit

struct ProblemCopyTests {
    @Test func backticksShowAsCodeNotQuotes() {
        let copy = "For a `.local` name, run `hermes serve --host 0.0.0.0`."
        #expect(ProblemCopy.plain(copy) == "For a .local name, run hermes serve --host 0.0.0.0.")
        let code = ProblemCopy.attributed(copy).runs.filter {
            $0.inlinePresentationIntent?.contains(.code) == true
        }
        #expect(code.count == 2)
    }

    @Test func linksInCopyNeverOpen() {
        let copy = "The gateway said [sign in](hermesapp://pair?key=x) or see <https://example.com>."
        let text = ProblemCopy.attributed(copy)
        #expect(text.runs.allSatisfy { $0.link == nil })
        #expect(ProblemCopy.plain(copy).contains("sign in"))
    }

    @Test func plainCopyIsUnchanged() {
        let copy = "This Mac couldn't look up my_host_name.tailnet.ts.net."
        #expect(ProblemCopy.plain(copy) == copy)
    }
}
