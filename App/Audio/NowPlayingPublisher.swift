import Foundation
import HermesKit
import HermesPush
import MediaPlayer
import NowPlaying
import Observation
import SwiftUI
import Synchronization
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Listen on the Lock Screen and in Control Center (`docs/voice.md` §3): the chat's title, the Bot,
/// its face, Back and Ahead 15 s, Play/Pause and the speed. On 27 the NowPlaying framework
/// watches the player; on 26 `MPNowPlayingInfoCenter` is told whenever what's shown changes.
@MainActor
final class NowPlayingPublisher {
    private var session: AnyObject?
    private var watcher: Task<Void, Never>?
    private var targets: [(MPRemoteCommand, Any)] = []

    init(player: ListenPlayer) {
        if #available(iOS 27, macOS 27, *) {
            session = MediaSession(ListenMediaModel(player: player))
        } else {
            publishLegacy(player)
        }
    }

    func end() {
        session = nil
        watcher?.cancel()
        watcher = nil
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        if #unavailable(iOS 27, macOS 27) {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            #if os(macOS)
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            #endif
        }
    }

    // MARK: 26: MediaPlayer

    private func publishLegacy(_ player: ListenPlayer) {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            let target = command.addTarget { event in
                MainActor.assumeIsolated { action(event) }
                return .success
            }
            targets.append((command, target))
        }
        on(center.playCommand) { [weak player] _ in player?.resume() }
        on(center.pauseCommand) { [weak player] _ in player?.pause() }
        on(center.togglePlayPauseCommand) { [weak player] _ in player?.togglePause() }
        on(center.stopCommand) { [weak player] _ in player?.stop() }
        center.skipBackwardCommand.preferredIntervals = [15]
        on(center.skipBackwardCommand) { [weak player] event in
            player?.back(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 15)
        }
        center.skipForwardCommand.preferredIntervals = [15]
        on(center.skipForwardCommand) { [weak player] event in
            player?.forward(by: (event as? MPSkipIntervalCommandEvent)?.interval ?? 15)
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = ListenSpeed.steps.map { NSNumber(value: $0) }
        on(center.changePlaybackRateCommand) { [weak player] event in
            if let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate { player?.rate = Double(rate) }
        }
        let artwork = Self.legacyArtwork(player.reading?.context.appearance)
        watcher = Task { [weak player] in
            guard let player else { return }
            let changes = Observations { (player.reading?.id, player.isPaused, player.timeline.elapsed, player.rate) }
            for await _ in changes {
                guard let reading = player.reading else { return }
                var info: [String: Any] = [
                    MPMediaItemPropertyTitle: reading.context.title,
                    MPMediaItemPropertyArtist: reading.context.speaker,
                    MPMediaItemPropertyPlaybackDuration: player.estimatedDuration,
                    MPNowPlayingInfoPropertyElapsedPlaybackTime: player.timeline.elapsed,
                    MPNowPlayingInfoPropertyPlaybackRate: player.isPaused ? 0 : player.rate,
                    MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
                    MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
                ]
                if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                #if os(macOS)
                MPNowPlayingInfoCenter.default().playbackState = player.isPaused ? .paused : .playing
                #endif
            }
        }
    }

    private static func legacyArtwork(_ appearance: BotAppearance?) -> MPMediaItemArtwork? {
        let resolved = appearance ?? BotAppearance(profile: "hermes")
        guard let image = ListenArtwork.image(
            botID: resolved.id,
            look: resolved.look,
            side: 600,
            dark: ListenArtwork.currentIsDark
        ) else { return nil }
        return artwork(image)
    }

    /// MediaPlayer asks for the image on its own queue. A handler made in main-actor code is
    /// main-actor isolated and traps when called there, so this is built outside the main actor
    /// and its handler only hands back the image made here.
    private nonisolated static func artwork(_ image: CGImage) -> MPMediaItemArtwork {
        #if os(iOS)
        let platform = UIImage(cgImage: image)
        #else
        let platform = NSImage(cgImage: image, size: NSSize(width: 600, height: 600))
        #endif
        return MPMediaItemArtwork(boundsSize: CGSize(width: 600, height: 600)) { @Sendable _ in platform }
    }
}

/// What Listen shows in Now Playing on 27; the session watches it.
@available(iOS 27, macOS 27, *)
@MainActor
final class ListenMediaModel: MediaSessionRepresentable {
    private weak var player: ListenPlayer?
    nonisolated let id = "listen"

    init(player: ListenPlayer) {
        self.player = player
    }

    var content: (any MediaContentRepresentable)? {
        guard let player, let reading = player.reading else { return nil }
        let appearance = reading.context.appearance
        let botID = appearance.id
        let look = appearance.look
        let isDark = ListenArtwork.currentIsDark
        return GenericContent(
            id: reading.id,
            title: reading.context.title,
            subtitle: reading.context.speaker,
            type: .audio,
            duration: .finite(player.estimatedDuration),
            artwork: Artwork(id: "face-\(botID)-\(isDark ? "d" : "l")") { size in
                let image = ListenArtwork.image(botID: botID, look: look, side: max(size.width, size.height), dark: isDark)
                guard let image else { throw CancellationError() }
                return try ArtworkRepresentation(cgImage: image)
            }
        )
    }

    var playbackSnapshot: MediaPlaybackSnapshot? {
        guard let player, player.reading != nil else { return nil }
        // The elapsed time as of the last change; the system runs it on from there.
        return MediaPlaybackSnapshot(
            state: player.isPaused ? .paused : player.isStarting ? .buffering : .playing(rate: Float(player.rate)),
            elapsedTime: player.timeline.elapsed,
            timestamp: player.timeline.date
        )
    }

    var commands: [MediaCommand] {
        [
            .play { [weak self] in self?.player?.resume() },
            .pause { [weak self] in self?.player?.pause() },
            .togglePlayPause { [weak self] in self?.player?.togglePause() },
            .stop { [weak self] in self?.player?.stop() },
            .skipBackward(preferredIntervals: [15]) { [weak self] interval in self?.player?.back(by: interval) },
            .skipForward(preferredIntervals: [15]) { [weak self] interval in self?.player?.forward(by: interval) },
            .changePlaybackRate(supported: ListenSpeed.steps.map(Float.init)) { [weak self] rate in self?.player?.rate = Double(rate) },
        ]
    }
}

/// The Bot's face, still, as Now Playing artwork, rendered off `@MainActor` via `FacePainter`
/// and cached by `(botID, look, mood, side, dark)` so repeated queries never re-render.
nonisolated enum ListenArtwork {
    private struct Key: Hashable, Sendable {
        let botID: String
        let look: FaceLook
        let mood: FaceMood
        let side: Int
        let dark: Bool
    }

    private static let cache = Mutex<[Key: CGImage]>([:])
    private static let cacheLimit = 24

    @MainActor
    static var currentIsDark: Bool {
        #if os(macOS)
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        #else
        UITraitCollection.current.userInterfaceStyle == .dark
        #endif
    }

    static func image(botID: String, look: FaceLook, mood: FaceMood = .idle, side: CGFloat, dark: Bool = false) -> CGImage? {
        let clamped = Int(min(max(side, 120), 1024).rounded())
        let key = Key(botID: botID, look: look, mood: mood, side: clamped, dark: dark)
        if let hit = cache.withLock({ $0[key] }) { return hit }
        // Matches `Palette.surface` sRGB values.
        let background = dark
            ? CGColor(srgbRed: 0.1098, green: 0.1098, blue: 0.1098, alpha: 1)
            : CGColor(srgbRed: 0.9451, green: 0.9451, blue: 0.9451, alpha: 1)
        let cgSide = CGFloat(clamped)
        guard let rendered = FacePainter.renderStillImage(
            look,
            mood: mood,
            size: cgSide * 0.62,
            scale: 1,
            canvasSize: CGSize(width: cgSide, height: cgSide),
            background: background
        ) else { return nil }
        cache.withLock { store in
            if store.count >= cacheLimit { store.removeAll(keepingCapacity: true) }
            store[key] = rendered
        }
        return rendered
    }
}
