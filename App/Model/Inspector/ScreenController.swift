import CoreGraphics
import CryptoKit
import Foundation
import HermesKit
import Observation

/// The Screen tab (`docs/inspector.md` §2): the Bot Screen, Hermes's own desktop on the gateway,
/// live. `display.observe` gives a single-use ticket for `WS /api/display/ws`, which carries raw
/// RFB; this app is the VNC viewer. Take Control and Hand Back move the lease
/// (`display.lease.acquire` / `release`); while Hermes holds it, the person's input is dropped.
@MainActor
@Observable
final class ScreenController {
    enum Phase: Equatable {
        case idle
        case connecting
        case live
        /// Closed, and why (4000 control taken, 4001 desktop gone, a refusal), as its
        /// `docs/errors.md` §10.3 row.
        case closed(Problem)
    }

    @ObservationIgnored private weak var inspector: InspectorModel?
    private(set) var status: BotScreenStatus?
    /// Starting the screen (`display.start`), and why it didn't.
    private(set) var isStarting = false
    var startError: Problem?
    private(set) var phase = Phase.idle
    private(set) var image: CGImage?
    private(set) var size = CGSize.zero
    private(set) var desktopName = ""
    private(set) var isChangingLease = false
    var leaseError: Problem?

    @ObservationIgnored private var viewerID: String?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var receiver: Task<Void, Never>?
    /// Decodes the stream and draws frames off the main actor; one per socket.
    @ObservationIgnored private var drawing: ScreenDrawing?
    @ObservationIgnored private var buttons: UInt8 = 0
    @ObservationIgnored private var retriedTicket = false

    init(inspector: InspectorModel) {
        self.inspector = inspector
    }

    /// The person holds the lease (their input reaches the screen).
    var personInControl: Bool {
        guard let status, status.holder == "human", let viewerID, let hash = status.viewerHash else { return false }
        return Self.hash(viewerID) == hash
    }

    /// Someone (another device) holds it.
    var someoneElseInControl: Bool {
        status?.holder == "human" && !personInControl
    }

    /// The screen is worth a tab: the gateway can run one and it's running.
    var isAvailable: Bool { status?.running == true }

    /// What's missing while it doesn't run: stopped, not installed, or no screen on this host
    /// (`docs/setup.md` §4.21).
    var setup: SetupStatus? {
        guard let status, let inspector else { return nil }
        return GatewaySetup.screen(status, profile: inspector.profile, gatewayName: inspector.gatewayMachineName)
    }

    private static func hash(_ viewerID: String) -> String {
        SHA256.hash(data: Data(viewerID.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    // MARK: Status and lease

    func refreshStatus() async {
        guard let roster = inspector?.workspace?.roster else { return }
        do {
            apply(status: try await roster.request("display.status", profileParams, timeout: .seconds(15)))
        } catch {
            // The tab then tries to connect anyway, and that failure says why (`insp.screenSilent`).
            ConnectionLog.logger.error("screen status: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
    }

    /// `display.lease`, broadcast to every client when control moves.
    func leaseChanged(_ payload: JSONValue) {
        status?.apply(lease: payload)
    }

    private func apply(status json: JSONValue) {
        status = BotScreenStatus(json: json)
    }

    /// Start Screen (`display.start`): Hermes starts the Bot's desktop and answers with its
    /// status, or says why it can't (missing packages, too little memory).
    func start() async {
        guard let roster = inspector?.workspace?.roster, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let result = try await roster.request("display.start", profileParams, timeout: .seconds(45))
            apply(status: result)
            startError = nil
        } catch {
            startError = Problem.screenStart(error, in: problemContext)
            await refreshStatus()
            return
        }
        if isAvailable {
            phase = .idle
            await connect()
        }
    }

    private var profileParams: [String: JSONValue] {
        guard let profile = inspector?.profile else { return [:] }
        return ["profile": .string(profile)]
    }

    func takeControl() async {
        guard let roster = inspector?.workspace?.roster, let viewerID else { return }
        isChangingLease = true
        defer { isChangingLease = false }
        var params = profileParams
        params["viewer_id"] = .string(viewerID)
        params["reason"] = .string(String(localized: "Taken from the Hermes app"))
        do {
            let result = try await roster.request("display.lease.acquire", params, timeout: .seconds(15))
            leaseChanged(result)
            leaseError = nil
        } catch {
            leaseError = Problem.screenLease(error, taking: true, in: problemContext)
        }
    }

    func handBack() async {
        guard let roster = inspector?.workspace?.roster, let viewerID else { return }
        isChangingLease = true
        defer { isChangingLease = false }
        releaseButtons()
        var params = profileParams
        params["viewer_id"] = .string(viewerID)
        do {
            let result = try await roster.request("display.lease.release", params, timeout: .seconds(15))
            leaseChanged(result)
            leaseError = nil
        } catch {
            leaseError = Problem.screenLease(error, taking: false, in: problemContext)
        }
    }

    private var problemContext: Problem.Context {
        inspector?.problemContext ?? Problem.Context(place: .backend)
    }

    // MARK: The stream

    /// Bumped by every disconnect: a connect still waiting on the gateway doesn't open a socket
    /// after the person left.
    @ObservationIgnored private var attempts = 0

    func connect() async {
        guard phase != .connecting, phase != .live else { return }
        guard let roster = inspector?.workspace?.roster, let backend = inspector?.backend else {
            // Without Bot Mode there's no screen to open, and a spinner would wait forever.
            phase = .closed(.screenWithoutBotMode(in: problemContext))
            return
        }
        attempts += 1
        let attempt = attempts
        phase = .connecting
        var params = profileParams
        if let viewerID { params["viewer_id"] = .string(viewerID) }
        do {
            let observed = try await roster.request("display.observe", params, timeout: .seconds(20))
            guard attempt == attempts else { return }
            guard let ticket = observed["ticket"]?.stringValue else {
                phase = .closed(.screenNotOpened(in: problemContext))
                return
            }
            viewerID = observed["viewer_id"]?.stringValue ?? viewerID
            apply(status: observed)
            let socket = await backend.displaySocket(ticket: ticket, path: observed["path"]?.stringValue ?? "api/display/ws")
            guard attempt == attempts else {
                socket.cancel()
                return
            }
            open(socket)
        } catch {
            guard attempt == attempts else { return }
            phase = .closed(.screenClosed(error, in: problemContext))
            // Refused because it isn't running: the tab says so, with Start Screen.
            await refreshStatus()
        }
    }

    private func open(_ socket: URLSessionWebSocketTask) {
        let drawing = ScreenDrawing()
        self.drawing = drawing
        self.socket = socket
        socket.resume()
        receiver = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard case .data(let data) = message else { continue }
                    // Decoding, blitting and the frame's image are made on the drawing actor,
                    // in order; only what the screen shows comes back here.
                    let drawn = await drawing.feed(data)
                    self?.apply(drawn, from: socket)
                } catch {
                    self?.socketEnded(socket)
                    return
                }
            }
        }
    }

    private func apply(_ drawn: ScreenDrawing.Drawn, from source: URLSessionWebSocketTask) {
        // A frame decoded for a socket that has since closed changes nothing.
        guard source === socket else { return }
        for event in drawn.events {
            switch event {
            case .send(let bytes):
                socket?.send(.data(bytes)) { _ in }
            case .ready(let width, let height, let name):
                size = CGSize(width: width, height: height)
                desktopName = name
                phase = .live
                retriedTicket = false
            case .resized(let width, let height):
                size = CGSize(width: width, height: height)
            case .failed(let reason):
                phase = .closed(.screenClosed(reason: reason))
                socket?.cancel(with: .normalClosure, reason: nil)
            default:
                break
            }
        }
        if let frame = drawn.image { image = frame }
    }

    private func socketEnded(_ ended: URLSessionWebSocketTask) {
        guard ended === socket else { return }
        let code = ended.closeCode.rawValue
        socket = nil
        switch code {
        case 4000:
            phase = .closed(.screenCloseCode(code, in: problemContext))
        case 4001:
            // The tab shows Start Screen in its place.
            status?.running = false
            phase = .closed(.screenCloseCode(code, in: problemContext))
        case 4401 where !retriedTicket:
            // The ticket expired on the way: ask for another once.
            retriedTicket = true
            phase = .idle
            Task { await connect() }
        case 4403:
            phase = .closed(.screenCloseCode(code, in: problemContext))
        default:
            if case .closed = phase { return }
            phase = .closed(.screenCloseCode(code, in: problemContext))
        }
    }

    func disconnect() {
        attempts += 1
        receiver?.cancel()
        receiver = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        // The decoder, the framebuffer and the last frame are a few megabytes each; the tab
        // is gone, so they go too.
        drawing = nil
        image = nil
        if phase == .live || phase == .connecting { phase = .idle }
    }

    // MARK: Input (only while the person holds the lease)

    /// A pointer at a point in screen pixels, with buttons held.
    func pointer(at point: CGPoint, buttons: UInt8) {
        guard personInControl else { return }
        self.buttons = buttons
        socket?.send(.data(RFBMessages.pointer(x: Int(point.x), y: Int(point.y), buttons: buttons))) { _ in }
    }

    func click(at point: CGPoint) {
        pointer(at: point, buttons: 1)
        pointer(at: point, buttons: 0)
    }

    /// A scroll step: wheel up (bit 3) or down (bit 4).
    func scroll(at point: CGPoint, up: Bool) {
        let bit: UInt8 = up ? 8 : 16
        pointer(at: point, buttons: bit)
        pointer(at: point, buttons: 0)
    }

    /// Keys from the person's keyboard (`ScreenKeyboard`), in order.
    func send(_ strokes: [ScreenKeyboard.Stroke]) {
        guard personInControl else { return }
        for stroke in strokes {
            socket?.send(.data(RFBMessages.key(stroke.keysym, down: stroke.down))) { _ in }
        }
    }

    private func releaseButtons() {
        guard buttons != 0 else { return }
        buttons = 0
        socket?.send(.data(RFBMessages.pointer(x: 0, y: 0, buttons: 0))) { _ in }
    }
}

/// The Bot Screen's stream, decoded and drawn off the main actor: the RFB decoder, the
/// framebuffer it paints and each finished update's image. The controller gets back the events
/// it acts on and the frame to show.
actor ScreenDrawing {
    struct Drawn: Sendable {
        /// Replies to send, the desktop's size and name, and failures, in stream order.
        var events: [RFBEvent] = []
        /// The screen after an update finished, when one did.
        var image: CGImage?
    }

    private let decoder = RFBDecoder()
    private var framebuffer = RFBFramebuffer()

    func feed(_ data: Data) -> Drawn {
        var drawn = Drawn()
        var finished = false
        for event in decoder.feed(data) {
            switch event {
            case .send, .failed:
                drawn.events.append(event)
            case .ready, .resized:
                framebuffer.apply(event)
                drawn.events.append(event)
            case .updateDone:
                finished = true
            default:
                framebuffer.apply(event)
            }
        }
        if finished { drawn.image = Self.makeImage(framebuffer) }
        return drawn
    }

    private static func makeImage(_ framebuffer: RFBFramebuffer) -> CGImage? {
        guard framebuffer.width > 0, framebuffer.height > 0 else { return nil }
        let data = Data(framebuffer.pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: framebuffer.width, height: framebuffer.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: framebuffer.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
