import AVKit
import MobileVLCKit
import ReelCore
import SwiftUI

struct MediaTrack: Identifiable, Equatable {
    let id: Int
    let name: String
}

/// What the controls show. Engines write it, views read it.
@MainActor @Observable
final class PlaybackState {
    var time: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var isBuffering = true
    var hasEnded = false
    var failed = false
    var rate: Float = 1
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var audioTrack: Int?
    var subtitleTrack: Int?
    var canUsePictureInPicture = false
}

@MainActor
protocol PlaybackEngine: AnyObject {
    var view: UIView { get }
    var state: PlaybackState { get }
    func load(_ url: URL, subtitles: [URL], at position: Double)
    func play()
    func pause()
    func seek(to seconds: Double)
    func setRate(_ rate: Float)
    func selectAudio(_ id: Int)
    func selectSubtitle(_ id: Int?)
    func startPictureInPicture()
    func stop()
}

enum EngineChooser {
    /// AVFoundation offers Picture in Picture, HDR and the lowest power use, but
    /// only opens MP4 and MOV. VLC plays everything else, MKV above all.
    @MainActor static func engine(for url: URL, subtitles: [URL], preference: EnginePreference) async -> any PlaybackEngine {
        guard preference == .automatic, subtitles.isEmpty, ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) else { return VLCEngine() }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true, let video = try? await asset.loadTracks(withMediaType: .video).first, (try? await video.load(.isDecodable)) == true else { return VLCEngine() }
        // A DTS track, for example, would play as silence.
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        for track in audio where (try? await track.load(.isDecodable)) != true { return VLCEngine() }
        return AVEngine()
    }
}

// MARK: - VLC

@MainActor
final class VLCEngine: NSObject, PlaybackEngine, VLCMediaPlayerDelegate {
    let view = UIView()
    let state = PlaybackState()
    private let player = VLCMediaPlayer()
    private var pendingPosition: Double = 0
    private var stopping = false

    override init() {
        super.init()
        view.backgroundColor = .black
        player.drawable = view
        player.delegate = self
    }

    func load(_ url: URL, subtitles: [URL], at position: Double) {
        let media = VLCMedia(url: url)
        // Starting inside the file avoids a flash of the opening frame.
        if position > 1 { media.addOption(":start-time=\(Int(position))") }
        pendingPosition = position
        state.time = position
        player.media = media
        player.play()
        for subtitle in subtitles { _ = player.addPlaybackSlave(subtitle, type: .subtitle, enforce: false) }
    }

    func play() { player.play(); state.isPlaying = true }
    func pause() { player.pause(); state.isPlaying = false }

    func seek(to seconds: Double) {
        let target = max(0, state.duration > 0 ? min(seconds, state.duration - 1) : seconds)
        state.time = target
        player.time = VLCTime(int: Int32(clamping: Int(target * 1000)))
    }

    func setRate(_ rate: Float) { player.rate = rate; state.rate = rate }
    func selectAudio(_ id: Int) { player.currentAudioTrackIndex = Int32(id); state.audioTrack = id }
    func selectSubtitle(_ id: Int?) { player.currentVideoSubTitleIndex = Int32(id ?? -1); state.subtitleTrack = id }
    func startPictureInPicture() {}

    func stop() {
        stopping = true
        player.delegate = nil
        player.stop()
        player.drawable = nil
    }

    nonisolated func mediaPlayerTimeChanged(_ notification: Notification) { Task { @MainActor in update() } }
    nonisolated func mediaPlayerStateChanged(_ notification: Notification) { Task { @MainActor in stateChanged() } }

    private func update() {
        guard !stopping else { return }
        state.time = Double(player.time.intValue) / 1000
        if let length = player.media?.length.intValue, length > 0 { state.duration = Double(length) / 1000 }
        state.isBuffering = false
        state.isPlaying = player.isPlaying
        refreshTracks()
    }

    private func stateChanged() {
        guard !stopping else { return }
        switch player.state {
        case .error: state.failed = true
        case .ended: state.hasEnded = true; state.isPlaying = false
        case .stopped:
            // VLC reports some unreadable files by stopping without ever starting.
            if state.duration == 0 { state.failed = true } else if state.time > state.duration - 5 { state.hasEnded = true }
            state.isPlaying = false
        case .opening: state.isBuffering = true
        case .buffering: state.isBuffering = !player.isPlaying
        case .playing: state.isBuffering = false; state.isPlaying = true; refreshTracks()
        case .paused: state.isBuffering = false; state.isPlaying = false
        case .esAdded: refreshTracks()
        @unknown default: break
        }
    }

    private func refreshTracks() {
        let audio = tracks(player.audioTrackIndexes, player.audioTrackNames)
        let subtitles = tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames)
        if audio != state.audioTracks { state.audioTracks = audio }
        if subtitles != state.subtitleTracks { state.subtitleTracks = subtitles }
        let currentAudio = Int(player.currentAudioTrackIndex), currentSubtitle = Int(player.currentVideoSubTitleIndex)
        let audioID = currentAudio >= 0 ? currentAudio : nil, subtitleID = currentSubtitle >= 0 ? currentSubtitle : nil
        if state.audioTrack != audioID { state.audioTrack = audioID }
        if state.subtitleTrack != subtitleID { state.subtitleTrack = subtitleID }
    }

    /// Index -1 is VLC's "disable" entry; the interface has its own.
    private func tracks(_ indexes: [Any]?, _ names: [Any]?) -> [MediaTrack] {
        zip(indexes ?? [], names ?? []).compactMap { index, name in
            guard let id = (index as? NSNumber)?.intValue, id >= 0 else { return nil }
            return MediaTrack(id: id, name: name as? String ?? "\(id)")
        }
    }
}

// MARK: - AVFoundation

@MainActor
final class AVEngine: NSObject, PlaybackEngine {
    private final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    private let layerView = LayerView()
    var view: UIView { layerView }
    let state = PlaybackState()
    private let player = AVPlayer()
    private var observations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var pictureInPicture: AVPictureInPictureController?
    private var audible: AVMediaSelectionGroup?
    private var legible: AVMediaSelectionGroup?

    override init() {
        super.init()
        view.backgroundColor = .black
        layerView.playerLayer.player = player
        player.allowsExternalPlayback = true
    }

    func load(_ url: URL, subtitles: [URL], at position: Double) {
        let item = AVPlayerItem(url: url)
        observations = [
            item.observe(\.status) { [weak self] item, _ in let status = item.status; Task { @MainActor in if status == .failed { self?.state.failed = true } } },
            player.observe(\.timeControlStatus) { [weak self] player, _ in
                let status = player.timeControlStatus
                Task { @MainActor in self?.state.isPlaying = status != .paused; self?.state.isBuffering = status == .waitingToPlayAtSpecifiedRate }
            },
        ]
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.state.hasEnded = true } }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in MainActor.assumeIsolated { if time.isNumeric { self?.state.time = time.seconds } } }
        player.replaceCurrentItem(with: item)
        if position > 1 { state.time = position; player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity) }
        player.play()
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pictureInPicture = AVPictureInPictureController(playerLayer: layerView.playerLayer)
            pictureInPicture?.canStartPictureInPictureAutomaticallyFromInline = true
            state.canUsePictureInPicture = true
        }
        Task { await loadDetails(item) }
    }

    private func loadDetails(_ item: AVPlayerItem) async {
        if let duration = try? await item.asset.load(.duration), duration.isNumeric { state.duration = duration.seconds }
        audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        func tracks(_ group: AVMediaSelectionGroup?) -> [MediaTrack] { (group?.options ?? []).enumerated().filter { !$0.element.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }.map { MediaTrack(id: $0.offset, name: $0.element.displayName) } }
        state.audioTracks = tracks(audible)
        state.subtitleTracks = tracks(legible)
        func current(_ group: AVMediaSelectionGroup?) -> Int? { group.flatMap { group in item.currentMediaSelection.selectedMediaOption(in: group).flatMap { group.options.firstIndex(of: $0) } } }
        state.audioTrack = current(audible)
        state.subtitleTrack = current(legible)
    }

    func play() { player.playImmediately(atRate: state.rate) }
    func pause() { player.pause() }

    func seek(to seconds: Double) {
        let target = max(0, state.duration > 0 ? min(seconds, state.duration - 0.5) : seconds)
        state.time = target
        state.hasEnded = false
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setRate(_ rate: Float) { state.rate = rate; player.defaultRate = rate; if state.isPlaying { player.rate = rate } }
    func selectAudio(_ id: Int) { if let audible { player.currentItem?.select(audible.options[id], in: audible); state.audioTrack = id } }
    func selectSubtitle(_ id: Int?) { if let legible { player.currentItem?.select(id.map { legible.options[$0] }, in: legible); state.subtitleTrack = id } }
    func startPictureInPicture() { pictureInPicture?.startPictureInPicture() }

    func stop() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        observations = []
        pictureInPicture = nil
        player.replaceCurrentItem(with: nil)
    }
}
