import CoreGraphics
import HermesMath
import Testing

@MainActor
struct MathRendererTests {
    @Test func drawsADisplayFormula() throws {
        let formula = try #require(MathRenderer.render(#"\frac{a}{b} + \sqrt{x^2 + 1}"#, fontSize: 20))
        #expect(formula.size.width > 20)
        #expect(formula.size.height > 20)
        #expect(formula.ascent > 0)
    }

    @Test func largerTypeDrawsLarger() throws {
        let small = try #require(MathRenderer.render("E = mc^2", fontSize: 16))
        let large = try #require(MathRenderer.render("E = mc^2", fontSize: 32))
        #expect(large.size.width > small.size.width * 1.5)
    }

    @Test func refusesWhatItCannotRead() {
        #expect(MathRenderer.render(#"\frac{a}{"#, fontSize: 20) == nil)
        #expect(MathRenderer.render(#"\notacommand{x}"#, fontSize: 20) == nil)
        #expect(MathRenderer.render("   ", fontSize: 20) == nil)
        #expect(MathRenderer.render("x", fontSize: 0) == nil)
        #expect(!MathRenderer.parses(#"\left( x"#))
        #expect(MathRenderer.parses(#"\sum_{i=1}^{n} i"#))
    }

    @Test func refusesHugeSources() {
        let long = String(repeating: "x+", count: MathRenderer.maxSource)
        #expect(MathRenderer.render(long, fontSize: 20) == nil)
    }
}
