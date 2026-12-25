import ReelCore
import SwiftUI

private struct EngineView: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { let container = UIView(); container.backgroundColor = .black; return container }
    func updateUIView(_ container: UIView, context: Context) {
        guard view.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
    }
}

struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let request: PlayerRequest
    @State private var controller: PlayerController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller { PlayerContent(controller: controller) }
        }
        .preferredColorScheme(.dark).environment(\.colorScheme, .dark)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .task {
            guard controller == nil else { return }
            let controller = PlayerController(request: request, model: model)
            self.controller = controller
            await controller.begin { dismiss() }
        }
        .onChange(of: phase) { _, phase in if phase != .active { controller?.save() } }
        .onDisappear { controller?.tearDown() }
    }
}

private struct PlayerContent: View {
    let controller: PlayerController
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing: Double?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            if let engine = controller.engine { EngineView(view: engine.view).ignoresSafeArea().accessibilityIdentifier("video") }
            gestures
            if controller.failed { failure } else {
                if showsControls { controls.transition(.opacity) }
                if controller.state?.isBuffering == true { ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false) }
                if let countdown = controller.countdown { upNext(countdown).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.2), value: showsControls)
        .animation(.snappy, value: controller.countdown == nil)
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.space) { controller.toggle(); reveal(); return .handled }
        .onKeyPress(.leftArrow) { controller.skip(-1); reveal(); return .handled }
        .onKeyPress(.rightArrow) { controller.skip(1); reveal(); return .handled }
        .onKeyPress(.escape) { controller.finish(); return .handled }
        .onAppear { focused = true; reveal() }
        .onChange(of: controller.state?.isPlaying) { reveal() }
    }

    /// Double taps on the sides skip, a single tap shows or hides the controls.
    private var gestures: some View {
        GeometryReader { proxy in
            Color.clear.contentShape(.rect)
                .gesture(SpatialTapGesture(count: 2).onEnded { tap in controller.skip(tap.location.x < proxy.size.width / 2 ? -1 : 1) }
                    .exclusively(before: TapGesture().onEnded { if showsControls { hideTask?.cancel(); showsControls = false } else { reveal() } }))
        }
        .ignoresSafeArea()
        .accessibilityLabel("Video").accessibilityAddTraits(.isButton).accessibilityHint("Shows the controls").accessibilityIdentifier("surface")
    }

    private func reveal() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, controller.state?.isPlaying == true, scrubbing == nil, !UIAccessibility.isVoiceOverRunning { showsControls = false }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack {
            HStack(spacing: 18) {
                Button { controller.finish() } label: { Image(systemName: "xmark").modifier(ControlIcon()) }.accessibilityLabel("Close").accessibilityIdentifier("closePlayer")
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: controller.title).font(.headline).lineLimit(1)
                    if let subtitle = controller.subtitle { Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                }
                Spacer()
                if controller.state?.canUsePictureInPicture == true { Button { controller.engine?.startPictureInPicture() } label: { Image(systemName: "pip.enter").modifier(ControlIcon()) }.accessibilityLabel("Picture in Picture") }
                speedMenu
                tracksMenu
            }
            Spacer()
            HStack(spacing: 64) {
                Button { controller.skip(-1); reveal() } label: { Image(systemName: "gobackward").font(.system(size: 34)).frame(width: 64, height: 64) }.accessibilityLabel("Back \(Int(controller.skipSeconds)) seconds")
                Button { controller.toggle(); reveal() } label: { Image(systemName: controller.state?.isPlaying == true ? "pause.fill" : "play.fill").font(.system(size: 50)).frame(width: 84, height: 84).contentTransition(.symbolEffect(.replace)) }
                    .accessibilityLabel(controller.state?.isPlaying == true ? "Pause" : "Play").accessibilityIdentifier("playPause")
                Button { controller.skip(1); reveal() } label: { Image(systemName: "goforward").font(.system(size: 34)).frame(width: 64, height: 64) }.accessibilityLabel("Forward \(Int(controller.skipSeconds)) seconds")
            }
            .opacity(controller.state?.isBuffering == true ? 0 : 1)
            Spacer()
            timeline
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 28).padding(.vertical, 18)
        .background {
            LinearGradient(stops: [.init(color: .black.opacity(0.65), location: 0), .init(color: .black.opacity(0.2), location: 0.3), .init(color: .black.opacity(0.2), location: 0.7), .init(color: .black.opacity(0.75), location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
        }
    }

    private var timeline: some View {
        let state = controller.state
        let duration = max(state?.duration ?? 0, 0.1)
        let time = scrubbing ?? state?.time ?? 0
        return VStack(spacing: 6) {
            HStack {
                if controller.next != nil { Spacer(); Button { Task { await controller.playNext() } } label: { Label("Next Episode", systemImage: "forward.end.fill").font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10).background(.white.opacity(0.16), in: Capsule()) } }
            }
            Slider(value: Binding(get: { min(time, duration) }, set: { scrubbing = $0 }), in: 0...duration) { editing in
                if editing { hideTask?.cancel() } else { if let target = scrubbing { controller.engine?.seek(to: target) }; scrubbing = nil; reveal() }
            }
            .tint(.white).accessibilityLabel("Position").accessibilityValue(Text(verbatim: Format.clock(time)))
            HStack {
                Text(verbatim: Format.clock(time)).accessibilityIdentifier("elapsed")
                Spacer()
                Text(verbatim: "−\(Format.clock(duration - time))")
            }
            .font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
        }
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: Binding(get: { controller.state?.rate ?? 1 }, set: { controller.engine?.setRate($0) })) {
                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { Text(verbatim: "\($0.formatted())×").tag($0) }
            }
        } label: { Image(systemName: "gauge.with.dots.needle.67percent").modifier(ControlIcon()) }
            .accessibilityLabel("Speed")
    }

    private var tracksMenu: some View {
        let state = controller.state
        return Menu {
            if let tracks = state?.audioTracks, !tracks.isEmpty {
                Section("Audio") { ForEach(tracks) { track in Button { controller.selectAudio(track) } label: { choice(track.name, state?.audioTrack == track.id) } } }
            }
            Section("Subtitles") {
                Button { controller.selectSubtitle(nil) } label: { choice(String(localized: "Off"), state?.subtitleTrack == nil) }
                ForEach(state?.subtitleTracks ?? []) { track in Button { controller.selectSubtitle(track) } label: { choice(track.name, state?.subtitleTrack == track.id) } }
            }
        } label: { Image(systemName: "captions.bubble").modifier(ControlIcon()) }
            .accessibilityLabel("Audio and Subtitles").accessibilityIdentifier("tracks")
    }

    @ViewBuilder private func choice(_ name: String, _ selected: Bool) -> some View { if selected { Label(name, systemImage: "checkmark") } else { Text(verbatim: name) } }

    // MARK: Overlays

    private func upNext(_ seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Next episode in \(seconds)").font(.subheadline).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
            Text(verbatim: [controller.next?.playable.episodeCode, controller.next?.playable.name].compactMap { $0 }.joined(separator: "  ")).font(.title3.weight(.semibold)).lineLimit(2)
            HStack(spacing: 12) {
                Button("Play Now") { Task { await controller.playNext() } }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                Button("Close") { controller.finish(saving: false) }.buttonStyle(.bordered).tint(.white)
            }
        }
        .padding(22).frame(maxWidth: 360, alignment: .leading)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(36)
    }

    private var failure: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.slash").font(.system(size: 46, weight: .light))
            Text("This file cannot be played here").font(.title2.weight(.semibold))
            Text("The file is safe on your device. Another player may be able to open it.").foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                ShareLink(item: controller.request.url) { Text("Open in Another App") }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                Button("Close") { controller.finish(saving: false) }.buttonStyle(.bordered).tint(.white)
            }
        }
        .padding(40)
    }
}

private struct ControlIcon: ViewModifier {
    func body(content: Content) -> some View { content.font(.system(size: 19, weight: .semibold)).frame(width: 46, height: 46).background(.white.opacity(0.14), in: Circle()).contentShape(.circle).hoverEffect(.highlight) }
}
