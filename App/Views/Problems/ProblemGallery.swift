#if DEBUG
import HermesKit
import SwiftUI

/// `-HERMES_PROBLEM <size>[:<id>]` (`docs/development.md`): the error views on their own page,
/// with sample problems in the design's words and a stand-in network, so Check Again walks the
/// steps live and lands on the same failure. `-HERMES_GALLERY_LOOK` sets the look.
struct ProblemGallery: View {
    let page: DebugLaunch.ProblemPage

    @State private var toast: String?

    var body: some View {
        Group {
            switch page.size {
            case .screen:
                ProblemSampleView(sample: sample(.card), size: .screen)
            case .toast:
                Color.clear
            default:
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) { sections }
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .background(Theme.canvas)
        .problemToast($toast)
        .onAppear {
            WidgetGalleryLook.apply()
            if [.toast, .all].contains(page.size) { toast = Self.recovered }
        }
        .task {
            // The first window can arrive after onAppear; set the look again once it's up.
            try? await Task.sleep(for: .milliseconds(400))
            WidgetGalleryLook.apply()
        }
        .onChange(of: toast) {
            // The toast leaves after 4 s; the gallery brings it back so it can be looked at.
            guard toast == nil, [.toast, .all].contains(page.size) else { return }
            Task {
                try? await Task.sleep(for: .seconds(1))
                toast = Self.recovered
            }
        }
    }

    @ViewBuilder private var sections: some View {
        if [.banner, .all].contains(page.size) {
            ProblemSampleView(sample: sample(.banner), size: .banner)
            if page.id == nil {
                ProblemSampleView(sample: ProblemSample.named("key.rejected"), size: .banner)
            }
        }
        if [.card, .all].contains(page.size) {
            ProblemSampleView(sample: sample(.card), size: .card)
        }
        if [.row, .all].contains(page.size) {
            ProblemSampleView(sample: sample(.row), size: .row)
            if page.id == nil {
                ProblemSampleView(sample: ProblemSample.named("chat.tooLarge"), size: .row)
            }
        }
    }

    private func sample(_ size: DebugLaunch.ProblemPage.Size) -> ProblemSample {
        if let id = page.id { return ProblemSample.named(id) }
        return switch size {
        case .banner: ProblemSample.named("bot.dns")
        case .row: ProblemSample.named("conn.lost")
        default: ProblemSample.named("conn.dns")
        }
    }

    private static let recovered = String(localized: "Back online · sent 2 messages")
}

/// One sample at one size, with its own presenter.
private struct ProblemSampleView: View {
    let size: DebugLaunch.ProblemPage.Size

    @State private var presenter: ProblemPresenter
    @State private var opened = false

    init(sample: ProblemSample, size: DebugLaunch.ProblemPage.Size) {
        self.size = size
        _presenter = State(initialValue: ProblemPresenter(
            problem: sample.problem, url: sample.url, context: sample.context, environment: sample.environment))
    }

    var body: some View {
        Group {
            switch size {
            case .screen: ProblemCard(presenter: presenter, size: .screen)
            case .banner: ProblemBanner(presenter: presenter) { opened = true }
            case .row: ProblemRow(presenter: presenter) { opened = true }
            default: ProblemCard(presenter: presenter)
            }
        }
        .sheet(isPresented: $opened) {
            ScrollView {
                ProblemCard(presenter: presenter).padding(20)
            }
            .presentationDetents([.large])
        }
    }
}

/// A sample problem: the error as Hermes would report it, where, and a stand-in network that
/// fails at the same step after a short wait per step.
private struct ProblemSample {
    let problem: Problem
    let url: URL?
    let context: Problem.Context
    let environment: ConnectionCheck.Environment?

    private nonisolated enum Failing: Sendable {
        case network(ConnectionCheck.PathSnapshot.Status), lookup, connect(HermesError.Reason), signIn
    }

    static func named(_ id: String) -> ProblemSample {
        switch id {
        case "conn.refused": checked(.unreachable(host: "studio-mac.local", reason: .cannotConnect), "http://studio-mac.local:8642", failing: .connect(.cannotConnect))
        case "conn.timeout": checked(.unreachable(host: "studio-mac", reason: .timedOut), "http://studio-mac:8642", failing: .connect(.timedOut))
        case "conn.offline": checked(.unreachable(host: "studio-mac", reason: .offline), "http://studio-mac:8642", failing: .network(.offline))
        case "conn.localNetwork": checked(.unreachable(host: "studio-mac.local", reason: .localNetworkDenied), "http://studio-mac.local:8642", failing: .network(.localNetworkDenied))
        case "key.rejected": checked(.unauthorized, "http://studio-mac:8642", failing: .signIn)
        case "bot.dns": checked(.unreachable(host: "studio-mac", reason: .nameNotFound), "http://studio-mac:19119", place: .backend, failing: .lookup)
        case "conn.lost": unchecked(.unreachable(host: "studio-mac", reason: .connectionLost))
        case "chat.tooLarge": unchecked(.requestTooLarge)
        case "chat.rateLimited": unchecked(.rateLimited)
        default: checked(.unreachable(host: "studio-mac", reason: .nameNotFound), "http://studio-mac:8642", failing: .lookup)
        }
    }

    private static func context(_ url: URL, place: Problem.Context.Place = .gateway) -> Problem.Context {
        var context = Problem.Context(url, place: place, name: "Studio Mac", device: device)
        context.version = "0.24"
        return context
    }

    private static func checked(_ error: HermesError, _ address: String, place: Problem.Context.Place = .gateway, failing: Failing) -> ProblemSample {
        let url = URL(string: address)!
        let context = context(url, place: place)
        let problem = Problem.of(error, in: context)
        let pause = Duration.milliseconds(700)
        let path: @Sendable () async -> ConnectionCheck.PathSnapshot = {
            try? await Task.sleep(for: pause)
            if case .network(let status) = failing { return ConnectionCheck.PathSnapshot(status: status) }
            return ConnectionCheck.PathSnapshot(status: .online)
        }
        let resolve: @Sendable (String) async -> ConnectionCheck.Resolution = { _ in
            try? await Task.sleep(for: pause)
            if case .lookup = failing { return .notFound }
            return .addresses(["100.64.0.12"])
        }
        let connect: @Sendable (String, Int) async -> HermesError.Reason? = { _, _ in
            try? await Task.sleep(for: pause)
            if case .connect(let reason) = failing { return reason }
            return nil
        }
        let answer: @Sendable (Problem.Context) async -> Problem? = { _ in
            try? await Task.sleep(for: pause)
            return nil
        }
        // Only the gateway samples check a key.
        var signIn: (@Sendable (Problem.Context) async -> Problem?)?
        if place == .gateway {
            signIn = { _ in
                try? await Task.sleep(for: pause)
                if case .signIn = failing { return problem }
                return nil
            }
        }
        let environment = ConnectionCheck.Environment(
            path: path, resolve: resolve, connect: connect, tls: { _, _ in nil }, answer: answer, signIn: signIn)
        return ProblemSample(problem: problem, url: url, context: context, environment: environment)
    }

    private static func unchecked(_ error: HermesError) -> ProblemSample {
        let url = URL(string: "http://studio-mac:8642")!
        let context = context(url)
        return ProblemSample(problem: Problem.of(error, in: context), url: nil, context: context, environment: nil)
    }

    private static var device: ClientApp.Device {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #endif
    }
}
#endif
