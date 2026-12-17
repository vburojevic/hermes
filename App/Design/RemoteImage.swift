import HermesKit
import SwiftUI

/// Where a remote picture is: still loading, shown, or failed, with the error that says why.
enum RemoteImagePhase {
    case empty
    case success(Image)
    case failure(any Error)

    var image: Image? {
        if case .success(let image) = self { image } else { nil }
    }
}

/// A picture from the web, loaded through `RemotePicture`, whose session never follows a
/// redirect to another server (`docs/architecture.md`). Whether a picture may load at all, by
/// itself or after a tap, is each caller's to decide (`WebLink`). One drawn in a small square (a
/// face, a thumbnail, a logo) names the square's side in points as `filling`, so it decodes at the
/// size it's drawn, not at the size of the largest place a picture shows.
struct RemoteImage<Content: View>: View {
    let url: URL
    var filling: CGFloat?
    var transaction = Transaction()
    @ViewBuilder let content: (RemoteImagePhase) -> Content

    @Environment(\.displayScale) private var displayScale
    @State private var phase = RemoteImagePhase.empty
    @State private var shown: RemotePicture.Request?

    private var request: RemotePicture.Request {
        RemotePicture.Request(url: url, filling: filling, scale: displayScale)
    }

    var body: some View {
        let current = request
        content(phase)
            .task(id: current) {
                // Shown already at this URL and pixel size: scrolling back doesn't decode again.
                guard shown != current else { return }
                // Keep the existing bitmap visible while upgrading the same URL to a new scale/size.
                if shown?.url != current.url {
                    if case .empty = phase {} else { phase = .empty }
                }
                do {
                    let image = try await RemotePicture.image(at: current.url, filling: current.side)
                    // Discard late results if the view moved to another URL or pixel size.
                    guard !Task.isCancelled, request == current else { return }
                    withTransaction(transaction) {
                        phase = .success(Image(decorative: image, scale: 1))
                        shown = current
                    }
                } catch {
                    guard !Task.isCancelled, request == current else { return }
                    if shown?.url != current.url {
                        withTransaction(transaction) { phase = .failure(error) }
                    }
                }
            }
    }
}

extension RemoteImage {
    /// The picture once it's there, and a placeholder until then, or when it fails.
    init<Picture: View, Placeholder: View>(
        url: URL, filling: CGFloat? = nil,
        @ViewBuilder content: @escaping (Image) -> Picture, @ViewBuilder placeholder: @escaping () -> Placeholder
    ) where Content == _ConditionalContent<Picture, Placeholder> {
        self.init(url: url, filling: filling) { phase in
            if let image = phase.image { content(image) } else { placeholder() }
        }
    }
}
