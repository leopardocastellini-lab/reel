import AVFoundation
import MediaPlayer
import ReelCore
import SwiftUI

/// Runs one viewing session: picks the engine, remembers the position and moves on to the next episode.
@MainActor @Observable
final class PlayerController {
    private(set) var engine: (any PlaybackEngine)?
    private(set) var request: PlayerRequest
    private(set) var title = ""
    private(set) var subtitle: String?
    private(set) var next: PlayableItem?
    private(set) var countdown: Int?
    private(set) var failed = false
    var state: PlaybackState? { engine?.state }

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var lastSaved: Double = -1
    @ObservationIgnored private var triedVLC = false
    @ObservationIgnored private var restoredTracks = false
    @ObservationIgnored private var close: () -> Void = {}

    init(request: PlayerRequest, model: AppModel) {
        self.request = request
        self.model = model
    }

    func begin(close: @escaping () -> Void) async {
        self.close = close
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        setUpRemoteCommands()
        await open(request)
    }

    private func open(_ request: PlayerRequest, forceVLC: Bool = false, at position: Double? = nil) async {
        self.request = request
        engine?.stop()
        failed = false
        countdown = nil
        restoredTracks = false
        guard let found = model.snapshot.locate(playableID: request.playableID) else { close(); return }
        title = found.item.title.displayTitle
        subtitle = found.playable.playable.episodeCode.map { [$0, found.playable.playable.name].compactMap { $0 }.joined(separator: "  ") }
        next = model.nextEpisode(after: request.playableID)
        let start = position ?? (found.playable.playable.isInProgress ? found.playable.playable.position : 0)
        let preference = forceVLC ? .vlc : EnginePreference(rawValue: UserDefaults.standard.string(forKey: Preference.engine) ?? "") ?? .automatic
        let engine = await EngineChooser.engine(for: request.url, subtitles: request.subtitles, preference: preference)
        triedVLC = engine is VLCEngine
        self.engine = engine
        engine.load(request.url, subtitles: request.subtitles, at: start)
        lastSaved = start
        watch(engine)
    }

    /// Looks at the engine four times a second: saves the position, notices the end and failures.
    private func watch(_ engine: any PlaybackEngine) {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.engine === engine else { return }
                let state = engine.state
                if state.failed { await self.recover(); return }
                if !self.restoredTracks, state.isPlaying, !state.audioTracks.isEmpty { self.restoreTracks(engine) }
                if abs(state.time - self.lastSaved) >= 5, state.duration > 0 { self.save() }
                if state.hasEnded { self.ended(); return }
            }
        }
    }

    /// A file AVFoundation gives up on gets a second chance with VLC.
    private func recover() async {
        guard let state, !triedVLC else { failed = true; return }
        await open(request, forceVLC: true, at: state.time)
    }

    func save() {
        guard let state, state.duration > 0 else { return }
        lastSaved = state.time
        model.recordPlayback(request.playableID, position: state.time, duration: state.duration)
        updateNowPlaying()
    }

    private func ended() {
        if let state { model.recordPlayback(request.playableID, position: state.duration, duration: state.duration) }
        guard next != nil, UserDefaults.standard.bool(forKey: Preference.autoplay) else { finish(saving: false); return }
        countdown = 8
        countdownTask = Task { [weak self] in
            while let self, let left = self.countdown, !Task.isCancelled {
                if left == 0 { await self.playNext(); return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self.countdown = left - 1 }
            }
        }
    }

    func playNext() async {
        countdownTask?.cancel()
        guard let next, let version = next.versions.first(where: { $0.file != nil }), let url = model.fileURL(version), let file = version.file, let paths = model.paths else { finish(saving: false); return }
        if let state, !state.hasEnded { save() }
        await open(PlayerRequest(titleID: request.titleID, playableID: next.id, versionID: version.id, url: url, subtitles: paths.subtitles(for: file)))
    }

    func finish(saving: Bool = true) {
        if saving { save() }
        tearDown()
        close()
    }

    func tearDown() {
        watcher?.cancel()
        countdownTask?.cancel()
        engine?.stop()
        engine = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.skipForwardCommand, center.skipBackwardCommand] { command.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Controls

    var skipSeconds: Double { Double(max(5, UserDefaults.standard.integer(forKey: Preference.skip))) }
    func toggle() { guard let engine else { return }; engine.state.isPlaying ? engine.pause() : engine.play(); if !engine.state.isPlaying { save() } }
    func skip(_ direction: Double) { if let engine { engine.seek(to: engine.state.time + direction * skipSeconds) } }

    func selectAudio(_ track: MediaTrack) {
        engine?.selectAudio(track.id)
        UserDefaults.standard.set(track.name, forKey: Preference.recentAudio)
    }

    func selectSubtitle(_ track: MediaTrack?) {
        engine?.selectSubtitle(track?.id)
        UserDefaults.standard.set(track?.name ?? "", forKey: Preference.recentSubtitle)
    }

    /// The next episode starts with the languages chosen for the last one.
    private func restoreTracks(_ engine: any PlaybackEngine) {
        restoredTracks = true
        let defaults = UserDefaults.standard
        if let name = defaults.string(forKey: Preference.recentAudio), let track = engine.state.audioTracks.first(where: { $0.name == name }), engine.state.audioTrack != track.id { engine.selectAudio(track.id) }
        if let name = defaults.string(forKey: Preference.recentSubtitle) {
            if name.isEmpty { if engine.state.subtitleTrack != nil { engine.selectSubtitle(nil) } } else if let track = engine.state.subtitleTracks.first(where: { $0.name == name }) { engine.selectSubtitle(track.id) }
        }
    }

    // MARK: Headphones and lock screen

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipSeconds)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipSeconds)]
        center.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.engine?.play() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.engine?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.toggle() }; return .success }
        center.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(1) }; return .success }
        center.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.skip(-1) }; return .success }
    }

    private func updateNowPlaying() {
        guard let state else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: [title, subtitle].compactMap { $0 }.joined(separator: " · "), MPMediaItemPropertyPlaybackDuration: state.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.time, MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? state.rate : 0,
        ]
    }
}
