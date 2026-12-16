import HermesKit
import Testing

struct TextChangesTests {
    @Test func sameTextChangesNothing() {
        #expect(TextChanges.between("a\nb", "a\nb") == .none)
    }

    @Test func addedLinesAreTintedAndCounted() {
        let changes = TextChanges.between("a\nb\nc", "a\nx\nb\nc\ny")
        #expect(changes.lines == [2, 5])
        #expect(changes.count == 2)
    }

    @Test func anEditedLineCountsOnce() {
        let changes = TextChanges.between("a\nb\nc", "a\nB\nc")
        #expect(changes.lines == [2])
        #expect(changes.count == 1)
    }

    @Test func removedLinesCountButTintNothing() {
        let changes = TextChanges.between("a\nb\nc\nd", "a\nd")
        #expect(changes.lines.isEmpty)
        #expect(changes.count == 2)
    }

    @Test func workingOffTheMainActorAgrees() async {
        let old = (1...2_000).map { "line \($0)" }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "line 1000\n", with: "line 1000\nadded\n")
        #expect(await TextChanges.working(from: old, to: new) == TextChanges.between(old, new))
        #expect(TextChanges.between(old, new).lines == [1001])
    }
}
