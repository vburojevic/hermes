import AVFoundation
import HermesKit
import HermesMarkdown
import OSLog
import SwiftUI

/// A paragraph that is one file or one service link, drawn as a card (docs/chat.md §3a). A
/// picture is `MarkdownImage`'s; this draws the rest.
struct ReplyCardView: View {
    let card: ReplyCard

    var body: some View {
        switch card {
        case .picture:
            EmptyView()
        case .file(let path, let name):
            ReplyAttachment(path: path, name: name)
        case .link(let link):
            ReplyLinkCard(card: link)
        }
    }
}

// MARK: - Files

/// What the gateway said about a file a reply sends, kept for the app's run so a card scrolled
/// back into view doesn't ask again. Only the most recent files are kept; a card that's on screen
/// holds its own state, so one let go of here is only asked again when it comes back.
private enum ReplyFileState: Equatable {
    case loading
    /// There, with its size when the server gave one.
    case ready(bytes: Int64?)
    /// The gateway answered 404: the file was moved or deleted since the reply.
    case missing
    /// No backend to read it through.
    case needsBotMode

    static var known = RecentCache<String, ReplyFileState>(capacity: 256)
}

/// A file Hermes sent: a video card when it plays here, a file card otherwise. Its size is asked
/// with a HEAD, so nothing is read until the person opens, saves or plays it.
private struct ReplyAttachment: View {
    let path: String
    let name: String

    @Environment(\.references) private var references
    @State private var state: ReplyFileState = .loading

    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "markdown")

    var body: some View {
        Group {
            if case .ready = state, MediaFileType(path: path)?.kind == .video {
                ReplyVideoCard(path: path, name: name)
            } else {
                ReplyFileCard(path: path, name: name, state: state)
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
        .task(id: path) { await load() }
    }

    private func load() async {
        if let known = ReplyFileState.known.value(for: path) {
            state = known
            return
        }
        guard case .file(let path, let profile) = references.gatewayPicture(.path(path)),
              let client = references.roster?.boardClient
        else {
            state = .needsBotMode
            return
        }
        let next: ReplyFileState
        do {
            next = .ready(bytes: try await client.fileSize(path, profile: profile))
        } catch BackendClient.Failure.http(404, _) {
            next = .missing
        } catch {
            guard !Task.isCancelled else { return }
            // Anything else still shows the file: Open and Save say what went wrong then.
            if let error = error as? URLError {
                Self.log.error("file size failed: \(error.code.rawValue, privacy: .public)")
            }
            state = .ready(bytes: nil)
            return
        }
        ReplyFileState.known.insert(next, for: path)
        state = next
    }
}

/// The file card (Elyx `replyFileCard`): its kind's tile, its name, its kind and size, then
/// Open in Inspector with Save and Share. A file that's gone says so and offers nothing; without
/// Bot Mode it offers to set it up.
private struct ReplyFileCard: View {
    let path: String
    let name: String
    let state: ReplyFileState

    @Environment(\.references) private var references
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var tile: CGFloat = 40
    @State private var settingUp = false

    private var kind: ReplyFileKind { ReplyFileKind(path: path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(12)
            switch state {
            case .ready:
                Rectangle().fill(Theme.hairline).frame(height: 1)
                actions
            case .needsBotMode:
                if let workspace = references.workspace {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    setUpBotMode(workspace)
                }
            case .loading, .missing:
                EmptyView()
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply.fileCard")
    }

    @ViewBuilder
    private var header: some View {
        if state == .loading {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.controlFill)
                    .frame(width: tile, height: tile)
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(Theme.controlFill).frame(width: 150, height: 10)
                    Capsule().fill(Theme.controlFill).frame(maxWidth: 230).frame(height: 10)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Loading \(name)"))
        } else {
            HStack(spacing: 12) {
                Image(systemName: kind.symbol)
                    .font(.system(size: tile * 0.42, weight: .semibold))
                    .foregroundStyle(state == .missing ? Theme.secondaryText : Theme.inkForeground)
                    .frame(width: tile, height: tile)
                    .background(state == .missing ? Theme.controlFill : Theme.ink,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.body)
                        .foregroundStyle(state == .missing ? Theme.secondaryText : Theme.primaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.middle)
                    Text(meta)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var meta: String {
        switch state {
        case .ready(let bytes): kind.meta(bytes: bytes)
        case .missing: String(localized: "No longer on the gateway")
        case .needsBotMode: String(localized: "Opening files needs Bot Mode")
        case .loading: kind.name
        }
    }

    /// One row; at accessibility sizes Save and Share go under the words, so the button's
    /// words wrap instead of being cut.
    private var actions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button {
                references.openInInspector(path)
            } label: {
                Label("Open in Inspector", systemImage: "sidebar.right")
                    .font(.body.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .foregroundStyle(Theme.primaryText)
            .help(Text("Open \(name) in the Inspector"))
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            FileSaveShare(file: sharedFile, placement: .card)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
    }

    private func setUpBotMode(_ workspace: BotWorkspace) -> some View {
        Button {
            settingUp = true
        } label: {
            Label("Set Up Bot Mode", systemImage: "gearshape")
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .foregroundStyle(Theme.primaryText)
        .padding(12)
        .sheet(isPresented: $settingUp) {
            NavigationStack {
                BotEditorView(mode: .edit(workspace.bot)) { settingUp = false }
            }
            #if os(macOS)
            .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
            #endif
        }
    }

    private var sharedFile: SharedFile { SharedFile(replyFile: path, references: references) }
}

// MARK: - Videos

/// The first frame and length of a video a reply sends, kept for the app's run. A poster is up
/// to 960 points a side, so only the most recent ones are kept; a card on screen holds its own.
private enum ReplyVideoPosters {
    static var known = RecentCache<String, (poster: CGImage?, seconds: Double?)>(capacity: 16)
}

/// A video Hermes sent (Elyx `replyVideoCard`): its first frame with a play button that opens
/// the full-screen viewer, Save and Share in the corner and its length below them. The poster
/// streams only the first frame's few ranges, through the gateway, and stops when the card
/// leaves the screen.
private struct ReplyVideoCard: View {
    let path: String
    let name: String

    @Environment(\.references) private var references
    @Environment(\.gatewayHosts) private var gatewayHosts
    @Environment(\.mediaViewer) private var viewer
    @Environment(\.mediaViewerNamespace) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var poster: CGImage?
    @State private var seconds: Double?

    var body: some View {
        ZStack {
            Color.black
            if let poster {
                Image(decorative: poster, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
            MediaPlayButton(name: name, size: 56, play: play)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            FileSaveShare(file: sharedFile, placement: .media)
                .padding(10)
        }
        .overlay(alignment: .bottomTrailing) {
            if let seconds {
                Text(MediaViewing.clock(seconds))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(12)
                    .accessibilityLabel(Text("Length \(MediaViewing.clock(seconds))"))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .modifier(MediaTransitionSource(id: MediaViewerRequest.replyTransitionID(path), namespace: namespace))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Video \(name)"))
        .accessibilityIdentifier("reply.videoCard")
        .task(id: path) { await loadPoster() }
    }

    private func play() {
        if let viewer {
            viewer.open(MediaViewerRequest(replyFile: path, kind: .video, references: references, gatewayHosts: gatewayHosts),
                        reducesMotion: reduceMotion)
        } else {
            references.openInInspector(path)
        }
    }

    private func loadPoster() async {
        if let known = ReplyVideoPosters.known.value(for: path) {
            poster = known.poster
            seconds = known.seconds
            return
        }
        guard case .file(let path, let profile) = references.gatewayPicture(.path(path)),
              let client = references.roster?.boardClient else { return }
        let loader = MediaStreamLoader(source: .gateway(client: client, path: path, profile: profile),
                                       type: MediaFileType(path: path)) { _ in }
        let first = await withTaskCancellationHandler {
            await Self.firstFrame(of: loader.asset())
        } onCancel: {
            loader.cancelAll()
        }
        loader.cancelAll()
        guard !Task.isCancelled else { return }
        ReplyVideoPosters.known.insert(first, for: path)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            poster = first.poster
            seconds = first.seconds
        }
    }

    /// A frame near the start and the length; either is nil when the stream didn't give it.
    @concurrent
    nonisolated private static func firstFrame(of asset: AVURLAsset) async -> (poster: CGImage?, seconds: Double?) {
        let duration = try? await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let poster = try? await generator.image(at: .zero).image
        let seconds = duration.map(\.seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return (poster, seconds)
    }

    private var sharedFile: SharedFile { SharedFile(replyFile: path, references: references) }
}

extension SharedFile {
    /// A file a reply sends: Save and Share read it only when asked, through the backend, held
    /// in memory.
    @MainActor
    init(replyFile path: String, references: ReferenceContext) {
        let client = references.roster?.boardClient
        let picture = references.gatewayPicture(.path(path))
        self.init(name: (path as NSString).lastPathComponent) {
            guard let client, case .file(let path, let profile) = picture else { throw URLError(.notConnectedToInternet) }
            return try await client.downloadFile(path, profile: profile).0
        }
    }
}

// MARK: - Links

/// A link to a service the app knows (Elyx `replyLinkCard`): the service's glyph, its name, what
/// the link is and its address. Everything comes from the address; nothing is fetched
/// (docs/chat.md §3a). It opens in the browser, as any web link in a reply does.
private struct ReplyLinkCard: View {
    let card: LinkCard

    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var tile: CGFloat = 40

    var body: some View {
        Button {
            if WebLink.opensFromChat(card.url) { openURL(card.url) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: tile * 0.4, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .frame(width: tile, height: tile)
                    .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.service.rawValue)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.secondaryText)
                    Text(card.title)
                        .font(.body)
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(2)
                    Text(card.address)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(12)
            .padding(.trailing, 4)
            .frame(maxWidth: 480, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(card.service.rawValue): \(card.title)"))
        .accessibilityHint(Text("Opens \(card.address) in the browser"))
        .accessibilityAddTraits(.isLink)
        .help(card.url.absoluteString)
        .accessibilityIdentifier("reply.linkCard")
    }

    private var symbol: String {
        switch card.service {
        case .youTube: "play.fill"
        case .vimeo: "video.fill"
        case .spotify: "headphones"
        case .soundCloud: "waveform"
        case .gitHub: "chevron.left.forwardslash.chevron.right"
        case .bilibili: "film.fill"
        }
    }
}
