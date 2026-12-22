import Testing
@testable import HermesKit

struct ComposerCargoTests {
    @Test func countsOnlyWhatThereIsInTheRowsOrder() {
        let cargo = ComposerCargo(pictures: 1, files: 2, skills: 0, quotes: 3)
        #expect(cargo.parts.map(\.kind) == [.pictures, .files, .quotes])
        #expect(cargo.parts.map(\.count) == [1, 2, 3])
        #expect(!cargo.isEmpty)
    }

    @Test func nothingToSendIsNoChip() {
        #expect(ComposerCargo(pictures: 0, files: 0, skills: 0, quotes: 0).isEmpty)
    }

    @Test(arguments: [
        ("Editing message 1 in Up Next · Send saves it", "Editing message 1 in Up Next"),
        ("Sends next · answer on the card", "Sends next"),
        ("Skill already added", "Skill already added"),
        (" · Send saves it", " · Send saves it"),
    ])
    func aStripKeepsItsFirstPart(line: String, short: String) {
        #expect(ComposerStripText.short(line) == short)
    }
}
