import HermesKit
import HermesMarkdown
import HermesMath
import os
import SwiftUI
import WebKit

/// A formula, a Mermaid diagram or a small SVG, drawn in the reply instead of its source
/// (docs/chat.md §3a). Each block can copy its source and open full size; one that can't be
/// drawn shows the source with a line saying so, and while the reply streams the source shows
/// as it arrives, so a half-written block never flashes an error.
struct RichBlockView: View {
    let block: RichBlock

    @Environment(\.markdownCaches) private var isSettled

    var body: some View {
        switch block {
        case .math(let source): MathBlock(source: source, isSettled: isSettled)
        case .diagram(let source): DiagramBlock(source: source, isSettled: isSettled)
        case .svg(let source): SVGBlock(source: source, isSettled: isSettled)
        }
    }
}

/// What each block draws, worked out once per source and text size rather than on every redraw
/// of its reply: a stream, a Copy or Source tap or a width change redraws the block, and each
/// redraw used to read the formula, lay out the diagram or clean the SVG again
/// (`docs/chat.md` §3c.10). A source that can't be drawn is kept too, so it isn't tried again.
/// On the main actor, which SwiftMath needs (it isn't thread-safe).
@MainActor
enum RichBlockDrawings {
    private struct FormulaKey: Hashable {
        let source: String
        let fontSize: CGFloat
    }

    private struct DiagramKey: Hashable {
        let source: String
        let nodeFont: CGFloat
        let labelFont: CGFloat
    }

    private static var formulas = RecentCache<FormulaKey, RenderedFormula?>(capacity: 64)
    private static var diagrams = RecentCache<DiagramKey, DiagramDrawing?>(capacity: 32)
    private static var pictures = RecentCache<String, SVGSanitizer.Result?>(capacity: 32)

    static func formula(_ source: String, fontSize: CGFloat) -> RenderedFormula? {
        formulas.value(for: FormulaKey(source: source, fontSize: fontSize)) { MathRenderer.render(source, fontSize: fontSize) }
    }

    static func diagram(_ source: String, nodeFont: CGFloat, labelFont: CGFloat) -> DiagramDrawing? {
        diagrams.value(for: DiagramKey(source: source, nodeFont: nodeFont, labelFont: labelFont)) {
            MermaidDiagram.parse(source).map { DiagramDrawing($0, nodeFont: nodeFont, labelFont: labelFont) }
        }
    }

    static func picture(_ source: String) -> SVGSanitizer.Result? {
        pictures.value(for: source) { SVGSanitizer.sanitize(source) }
    }
}

// MARK: - Math

private struct MathBlock: View {
    let source: String
    let isSettled: Bool

    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 20
    @State private var expanded = false

    var body: some View {
        let formula = isSettled ? RichBlockDrawings.formula(source, fontSize: fontSize) : nil
        RichBlockChrome(
            title: String(localized: "Math"), source: source,
            note: isSettled && formula == nil ? .failed(String(localized: "Couldn't draw this formula. Showing what Hermes wrote.")) : nil,
            onExpand: formula == nil ? nil : { expanded = true }
        ) {
            if let formula {
                WideContent(width: formula.size.width) {
                    FormulaImage(formula: formula)
                }
                .accessibilityElement()
                .accessibilityLabel(Text("Formula: \(source)"))
            } else {
                RichSource(source: source, language: "latex")
            }
        }
        .richExpansion(isPresented: $expanded, title: String(localized: "Math"), source: source) {
            if let large = RichBlockDrawings.formula(source, fontSize: fontSize * 1.6) {
                FormulaImage(formula: large)
            }
        }
    }
}

private struct FormulaImage: View {
    let formula: RenderedFormula

    var body: some View {
        Image(platformImage: formula.image)
            .renderingMode(.template)
            .resizable()
            .foregroundStyle(Theme.primaryText)
            .frame(width: formula.size.width, height: formula.size.height)
    }
}

// MARK: - Diagram

private struct DiagramBlock: View {
    let source: String
    let isSettled: Bool

    @ScaledMetric(relativeTo: .subheadline) private var nodeFont: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var labelFont: CGFloat = 12
    @State private var showsSource = false
    @State private var expanded = false

    var body: some View {
        let drawing = isSettled ? RichBlockDrawings.diagram(source, nodeFont: nodeFont, labelFont: labelFont) : nil
        RichBlockChrome(
            title: String(localized: "Diagram"), source: source,
            showsSource: drawing == nil ? nil : $showsSource,
            note: isSettled && drawing == nil ? .failed(String(localized: "Couldn't draw this diagram. Showing what Hermes wrote.")) : nil,
            onExpand: drawing == nil ? nil : { expanded = true }
        ) {
            if let drawing, !showsSource {
                WideContent(width: drawing.layout.size.width) {
                    DiagramCanvas(drawing: drawing, plate: Theme.surface)
                }
            } else {
                RichSource(source: source, language: "mermaid")
            }
        }
        .richExpansion(isPresented: $expanded, title: String(localized: "Diagram"), source: source) {
            if let drawing { DiagramCanvas(drawing: drawing, plate: Theme.canvas) }
        }
    }
}

/// A diagram's words measured and its layout worked out: the canvas draws exactly this.
struct DiagramDrawing {
    let diagram: MermaidDiagram
    let layout: MermaidLayout
    let nodeFont: CGFloat
    let labelFont: CGFloat
    /// Each node's words, measured once: the canvas draws them in these.
    let nodeWords: [CGSize]
    /// Each line's words, measured once, or nil for a line without any.
    let labelWords: [CGSize?]
    /// What VoiceOver reads: each line as "from, to", with its words.
    let spoken: String

    /// The room around a node's words.
    static let padding = CGSize(width: 14, height: 8)

    init(_ diagram: MermaidDiagram, nodeFont: CGFloat, labelFont: CGFloat) {
        self.diagram = diagram
        self.nodeFont = nodeFont
        self.labelFont = labelFont
        // Words wrap at about ten of their own size, so a node stays a node at every text size.
        let wrap = max(150, nodeFont * 10)
        let nodeWords = diagram.nodes.map { Self.measure($0.label, size: nodeFont, width: wrap) }
        let nodeSizes = zip(diagram.nodes, nodeWords).map { node, words -> CGSize in
            var size = CGSize(width: words.width + Self.padding.width * 2, height: words.height + Self.padding.height * 2)
            switch node.shape {
            case .circle:
                let side = max(size.width, size.height)
                size = CGSize(width: side, height: side)
            case .decision, .stadium:
                size.width += size.height / 2
            case .box, .rounded:
                break
            }
            return size
        }
        let labelSizes = diagram.edges.map { edge in edge.label.map { Self.measure($0, size: labelFont, width: wrap) } }
        self.nodeWords = nodeWords
        labelWords = labelSizes
        layout = MermaidLayout(diagram: diagram, nodeSizes: nodeSizes, labelSizes: labelSizes)
        spoken = Self.spoken(diagram)
    }

    /// The words' size in the system font, as the canvas draws them.
    static func measure(_ text: String, size: CGFloat, width: CGFloat) -> CGSize {
        #if os(macOS)
        let font = NSFont.systemFont(ofSize: size)
        #else
        let font = UIFont.systemFont(ofSize: size)
        #endif
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
        // A little slack, so SwiftUI's own line breaking never wraps a word the measure kept.
        return CGSize(width: ceil(rect.width) + 2, height: ceil(rect.height))
    }

    private static func spoken(_ diagram: MermaidDiagram) -> String {
        let lines = diagram.edges.map { edge in
            let from = diagram.nodes[edge.from].label, to = diagram.nodes[edge.to].label
            return edge.label.map { "\(from) to \(to), \($0)" } ?? "\(from) to \(to)"
        }
        let lone = diagram.nodes.indices
            .filter { index in !diagram.edges.contains { $0.from == index || $0.to == index } }
            .map { diagram.nodes[$0].label }
        return (lines + lone).joined(separator: "; ")
    }
}

/// The whole diagram in one canvas: one view however many nodes it has, and nothing to lay out
/// a row at a time.
private struct DiagramCanvas: View {
    let drawing: DiagramDrawing
    /// What the diagram sits on: a line's words stand on a plate of it, so the line stops at them.
    let plate: Color

    var body: some View {
        let drawing = drawing, plate = plate
        Canvas { context, _ in
            Self.draw(drawing, plate: plate, in: &context)
        }
        .environment(\.multilineTextAlignment, .center)
        .frame(width: drawing.layout.size.width, height: drawing.layout.size.height)
        .accessibilityElement()
        .accessibilityLabel(Text("Diagram: \(drawing.spoken)"))
    }

    private static func draw(_ drawing: DiagramDrawing, plate: Color, in context: inout GraphicsContext) {
        let diagram = drawing.diagram, layout = drawing.layout
        for route in layout.routes {
            let edge = diagram.edges[route.edge]
            guard route.points.count >= 2 else { continue }
            var line = Path()
            line.addLines(route.points)
            let style: StrokeStyle = switch edge.style {
            case .solid: StrokeStyle(lineWidth: 1)
            case .dotted: StrokeStyle(lineWidth: 1, dash: [3, 3])
            case .thick: StrokeStyle(lineWidth: 2)
            }
            context.stroke(line, with: .color(Theme.tertiaryText), style: style)
            if edge.arrow {
                context.fill(arrowhead(at: route.points[route.points.count - 1], from: route.points[route.points.count - 2]),
                             with: .color(Theme.tertiaryText))
            }
            if edge.backArrow {
                context.fill(arrowhead(at: route.points[0], from: route.points[1]), with: .color(Theme.tertiaryText))
            }
        }
        // Words after every line, so no line runs over another line's words.
        for route in layout.routes {
            if let label = diagram.edges[route.edge].label, let center = route.labelCenter,
               let size = drawing.labelWords[route.edge] {
                let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
                context.fill(Path(roundedRect: rect.insetBy(dx: -MermaidLayout.labelPlate, dy: -1), cornerRadius: 4, style: .continuous), with: .color(plate))
                context.draw(Text(label).font(.system(size: drawing.labelFont)).foregroundStyle(Theme.secondaryText), in: rect)
            }
        }
        for (index, node) in diagram.nodes.enumerated() {
            let frame = layout.frames[index]
            let shape: Path = switch node.shape {
            case .box: Path(roundedRect: frame, cornerRadius: 8, style: .continuous)
            case .rounded: Path(roundedRect: frame, cornerRadius: 14, style: .continuous)
            case .decision, .stadium: Path(roundedRect: frame, cornerRadius: frame.height / 2, style: .continuous)
            case .circle: Path(ellipseIn: frame)
            }
            context.fill(shape, with: .color(Theme.surfaceRaised))
            context.stroke(shape, with: .color(Theme.hairline), lineWidth: 1)
            let words = drawing.nodeWords[index]
            let rect = CGRect(x: frame.midX - words.width / 2, y: frame.midY - words.height / 2, width: words.width, height: words.height)
            context.draw(Text(node.label).font(.system(size: drawing.nodeFont)).foregroundStyle(Theme.primaryText), in: rect)
        }
    }

    /// An 8 by 6 point arrowhead with its tip on `tip`, pointing away from `from`.
    private static func arrowhead(at tip: CGPoint, from: CGPoint) -> Path {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        let length: CGFloat = 8, half: CGFloat = 3
        let base = CGPoint(x: tip.x - cos(angle) * length, y: tip.y - sin(angle) * length)
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: base.x + sin(angle) * half, y: base.y - cos(angle) * half))
        path.addLine(to: CGPoint(x: base.x - sin(angle) * half, y: base.y + cos(angle) * half))
        path.closeSubpath()
        return path
    }
}

// MARK: - SVG

private struct SVGBlock: View {
    let source: String
    let isSettled: Bool

    @State private var showsSource = false
    @State private var expanded = false

    /// The room a picture without a size takes.
    static let defaultSize = CGSize(width: 320, height: 160)

    var body: some View {
        let picture = isSettled ? RichBlockDrawings.picture(source) : nil
        RichBlockChrome(
            title: String(localized: "SVG"), source: source,
            showsSource: picture == nil ? nil : $showsSource,
            note: isSettled && picture == nil
                ? .failed(String(localized: "Couldn't draw this SVG. Showing what Hermes wrote."))
                : picture?.removedSomething == true && !showsSource ? .removed : nil,
            onExpand: picture == nil ? nil : { expanded = true }
        ) {
            if let picture, !showsSource {
                SVGFitted(picture: picture, maxWidth: nil)
            } else {
                RichSource(source: source, language: "xml")
            }
        }
        .richExpansion(isPresented: $expanded, title: String(localized: "SVG"), source: source) {
            if let picture { SVGFitted(picture: picture, maxWidth: 900) }
        }
    }
}

/// The picture at its own aspect, as wide as the reply allows (or `maxWidth`), never wider than
/// it asks to be drawn.
private struct SVGFitted: View {
    let picture: SVGSanitizer.Result
    let maxWidth: CGFloat?

    @State private var room: CGFloat = 0

    var body: some View {
        let natural = picture.size.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? SVGBlock.defaultSize
        let limit = maxWidth ?? (room > 0 ? room : natural.width)
        let width = min(natural.width, limit)
        let height = width * natural.height / natural.width
        SVGPicture(svg: picture.svg, isStill: picture.isStill, size: CGSize(width: width, height: height))
            .frame(width: width, height: height)
            .frame(maxWidth: maxWidth == nil ? .infinity : width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if maxWidth == nil { room = $0 } }
            .accessibilityElement()
            .accessibilityLabel(Text("Picture"))
            .accessibilityAddTraits(.isImage)
    }
}

/// The picture in its page. A still one is shown as the image its page drew, once it has drawn,
/// so no page (and no web content process) stays open for a settled reply's picture; one that
/// moves keeps its page.
private struct SVGPicture: View {
    let svg: String
    let isStill: Bool
    let size: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// Bumped when the page's image is kept, so the view shows it.
    @State private var kept = 0

    var body: some View {
        let _ = kept
        let key = SVGSnapshots.key(svg: svg, size: size, dark: colorScheme == .dark, increasedContrast: contrast == .increased)
        if isStill, let image = SVGSnapshots.image(for: key) {
            Image(decorative: image, scale: CGFloat(image.width) / max(size.width, 1))
                .resizable()
        } else {
            StillSVG(svg: svg, drawn: isStill ? { image, drawnSize in
                // A page photographed at a size it no longer has is not this picture.
                guard abs(drawnSize.width - size.width) < 0.5, abs(drawnSize.height - size.height) < 0.5 else { return }
                SVGSnapshots.keep(image, for: key)
                kept += 1
            } : nil)
        }
    }
}

/// The images still pictures' pages drew, by picture, size, appearance and contrast, bounded by
/// the memory they hold.
private enum SVGSnapshots {
    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static func key(svg: String, size: CGSize, dark: Bool, increasedContrast: Bool) -> NSString {
        let size = "\(Int((size.width * 4).rounded()))x\(Int((size.height * 4).rounded()))"
        return "\(dark ? "dark" : "light") \(increasedContrast ? "more" : "normal") \(size) \(svg)" as NSString
    }

    static func image(for key: NSString) -> CGImage? { images.object(forKey: key) }

    static func keep(_ image: CGImage, for key: NSString) {
        images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        #if DEBUG
        StillWebView.logger.debug("svg picture: kept its page's image, \(image.width)x\(image.height) px")
        #endif
    }
}

/// A cleaned SVG drawn in a page that runs nothing and loads nothing: scripts off, Lockdown
/// Mode, no cookies or storage, a policy that allows only inline styles and `data:` pictures,
/// and the reply pages' rule list that blocks every address (`InlinePage.ruleList`). It takes
/// no taps or scrolls, so the chat scrolls over it.
private struct StillSVG {
    let svg: String
    /// Told the page's image once it has drawn, with the size it drew at.
    var drawn: ((CGImage, CGSize) -> Void)?

    static let policy = "default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:"

    var html: String {
        """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="\(Self.policy)">\
        <meta name="viewport" content="width=device-width, initial-scale=1">\
        <style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}\
        svg{display:block;width:100vw;height:100vh}</style></head><body>\(svg)</body></html>
        """
    }

    func makeWebView(_ coordinator: StillSVGDrawing) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if os(iOS)
        configuration.dataDetectorTypes = []
        #endif
        let view = StillWebView(frame: .zero, configuration: configuration)
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        #endif
        coordinator.drawn = drawn
        view.navigationDelegate = coordinator
        load(svg, into: view)
        return view
    }

    func update(_ view: WKWebView, _ coordinator: StillSVGDrawing) {
        coordinator.drawn = drawn
        guard let view = view as? StillWebView, view.shown != svg else { return }
        load(svg, into: view)
    }

    /// A picture scrolled away lets go of its page at once: the load waiting for a window, the
    /// delegate and the rule list, so neither the view nor its web content process lingers.
    static func dismantle(_ view: WKWebView, _ coordinator: StillSVGDrawing) {
        coordinator.drawn = nil
        (view as? StillWebView)?.cancelPending()
        view.navigationDelegate = nil
        view.stopLoading()
        view.configuration.userContentController.removeAllContentRuleLists()
    }

    private func load(_ svg: String, into view: WKWebView) {
        guard let view = view as? StillWebView else { return }
        view.shown = svg
        let html = html
        view.whenShown { [weak view] in
            // Nothing loads until the rule list that blocks the network is in place.
            Task { @MainActor [weak view] in
                let rules = await InlinePage.ruleList()
                guard let view, let rules, view.shown == svg else { return }
                view.configuration.userContentController.removeAllContentRuleLists()
                view.configuration.userContentController.add(rules)
                view.loadHTMLString(html, baseURL: nil)
                #if DEBUG
                view.opened = true
                StillWebView.logger.debug("svg picture: page opened")
                #endif
            }
        }
    }
}

/// A web view that only shows: on the Mac it lets clicks and scrolls through to the chat.
///
/// SwiftUI makes and drops these views while it measures a reply's blocks, before the reply is in
/// a window, so a page loads only once its view is shown: a view that is only measured never
/// opens a page (or a web content process).
private final class StillWebView: WKWebView {
    var shown: String?
    /// The page's load, waiting for the view to be in a window.
    private var pending: (() -> Void)?

    func whenShown(_ load: @escaping () -> Void) {
        pending = load
        startIfShown()
    }

    func cancelPending() {
        pending = nil
        shown = nil
    }

    private func startIfShown() {
        guard window != nil, let load = pending else { return }
        pending = nil
        load()
    }

    #if DEBUG
    nonisolated static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "frames")
    var opened = false
    isolated deinit { if opened { Self.logger.debug("svg picture: page closed") } }
    #endif

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        startIfShown()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        startIfShown()
    }
    #endif
}

/// Photographs a still picture's page once it has loaded, for `SVGPicture` to show instead.
private final class StillSVGDrawing: NSObject, WKNavigationDelegate {
    var drawn: ((CGImage, CGSize) -> Void)?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let size = webView.bounds.size
        guard drawn != nil, size.width > 0, size.height > 0, webView.window != nil else { return }
        // After the page's next paint, so the picture is in it.
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] image, _ in
            #if os(macOS)
            let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let picture = image?.cgImage
            #endif
            guard let picture, picture.width > 0 else { return }
            self?.drawn?(picture, size)
        }
    }
}

#if os(macOS)
extension StillSVG: NSViewRepresentable {
    func makeCoordinator() -> StillSVGDrawing { StillSVGDrawing() }
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
    static func dismantleNSView(_ view: WKWebView, coordinator: StillSVGDrawing) { dismantle(view, coordinator) }
}
#else
extension StillSVG: UIViewRepresentable {
    func makeCoordinator() -> StillSVGDrawing { StillSVGDrawing() }
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
    static func dismantleUIView(_ view: WKWebView, coordinator: StillSVGDrawing) { dismantle(view, coordinator) }
}
#endif

// MARK: - Shared parts

/// A rich block's card: its name, its buttons (Source, Copy, Expand), what it draws and a line
/// under it when something needs saying.
private struct RichBlockChrome<Content: View>: View {
    enum Note: Equatable {
        case failed(String)
        case removed
    }

    let title: String
    let source: String
    var showsSource: Binding<Bool>?
    var note: Note?
    var onExpand: (() -> Void)?
    @ViewBuilder var content: Content

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                // The buttons keep their size at the largest text sizes, so the title gives way on
                // one line rather than wrapping a letter at a time.
                Text(title)
                    .font(Theme.Typography.caption.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if let showsSource {
                    RichIconButton(symbol: "chevron.left.forwardslash.chevron.right", isOn: showsSource.wrappedValue,
                                   label: showsSource.wrappedValue ? Text("Hide source") : Text("Show source")) {
                        withAnimation(Theme.snappy) { showsSource.wrappedValue.toggle() }
                    }
                }
                RichIconButton(symbol: copied ? "checkmark" : "doc.on.doc", isOn: false,
                               label: copied ? Text("Copied") : Text("Copy source")) {
                    Pasteboard.copy(source)
                    withAnimation(Theme.snappy) { copied = true }
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        withAnimation(Theme.snappy) { copied = false }
                    }
                }
                if let onExpand {
                    RichIconButton(symbol: "arrow.up.left.and.arrow.down.right", isOn: false, label: Text("Open full size"), action: onExpand)
                }
            }
            content
                .frame(maxWidth: .infinity, alignment: showsSource?.wrappedValue == true || note != nil ? .leading : .center)
            switch note {
            case .failed(let words):
                Label(words, systemImage: "exclamationmark.triangle")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .labelStyle(RichNoteLabel(tint: Theme.caution))
            case .removed:
                Label("Scripts and links removed", systemImage: "lock.shield")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .labelStyle(RichNoteLabel(tint: Theme.secondaryText))
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .surface(radius: Theme.Radius.code)
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }
}

private struct RichNoteLabel: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

/// A 28 point icon button in a rich block's header; a toggle that's on sits on a filled circle.
/// It grows with the text only up to a 44 point tap target, so at the largest sizes the block's
/// title keeps its room (docs/chat.md §3a.4).
private struct RichIconButton: View {
    let symbol: String
    let isOn: Bool
    let label: Text
    let action: () -> Void

    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 28

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Typography.caption.weight(.medium))
                .contentTransition(.symbolEffect(.replace))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: min(side, 44), height: min(side, 44))
                .background(isOn ? Theme.controlFill : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.secondaryText)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(label)
    }
}

/// The block's source, tinted where the highlighter knows the language, wrapping to the reply.
private struct RichSource: View {
    let source: String
    let language: String

    @Environment(\.markdownCaches) private var caches

    var body: some View {
        let shown = CodeBlockLayout.shown(source)
        CodeBlockView.renderedText(shown.text, language: language, caches: caches)
            .font(Theme.Typography.code)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// Content of a fixed width: centered when the reply has room for it, scrolled sideways when it
/// doesn't. The room is read from a zero-height row, so the block never grows to its content.
/// Until the room is known it scrolls: content laid out at its own width on that first pass
/// would widen the reply, and the row would then read that wider room and keep it.
private struct WideContent<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: Content

    @State private var room: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            if room > 0, width <= room {
                content
            } else {
                ScrollView(.horizontal, showsIndicators: false) { content }
            }
        }
    }
}

// MARK: - Full size

private extension View {
    /// The block full size, over the chat on iPhone and iPad and in a sheet on the Mac.
    func richExpansion(isPresented: Binding<Bool>, title: String, source: String, @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented) {
            RichBlockExpanded(title: title, source: source, content: content)
                .frame(minWidth: 640, idealWidth: 860, minHeight: 440, idealHeight: 620)
        }
        #else
        fullScreenCover(isPresented: isPresented) {
            RichBlockExpanded(title: title, source: source, content: content)
        }
        #endif
    }
}

private struct RichBlockExpanded<Content: View>: View {
    let title: String
    let source: String
    @ViewBuilder var content: () -> Content

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    content()
                        .padding(24)
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                }
            }
            .background(Theme.canvas)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(copied ? "Copied" : "Copy Source", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        Pasteboard.copy(source)
                        withAnimation(Theme.snappy) { copied = true }
                    }
                    ShareLink(item: source) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
        }
    }
}
