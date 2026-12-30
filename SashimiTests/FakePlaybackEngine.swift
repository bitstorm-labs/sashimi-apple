import Combine
import UIKit
@testable import Sashimi

/// Test double for `PlaybackEngine`: records every call and republishes
/// whatever state a test pushes through `emit`.
@MainActor final class FakePlaybackEngine: PlaybackEngine {
    let kind: PlaybackEngineKind
    private let subject = CurrentValueSubject<PlaybackEngineState, Never>(PlaybackEngineState())

    var state: PlaybackEngineState {
        get { subject.value }
        set { subject.send(newValue) }
    }
    var statePublisher: AnyPublisher<PlaybackEngineState, Never> { subject.eraseToAnyPublisher() }
    var rate: Float = 1
    var volume: Float = 1

    struct Load { let url: URL; let start: Double; let headers: [String: String]; let subtitlesOff: Bool }
    private(set) var loads: [Load] = []
    private(set) var seeks: [Double] = []
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var stopCount = 0
    private(set) var selectedAudio: [Int?] = []
    private(set) var selectedSubtitle: [Int?] = []
    struct ExternalSubtitle { let url: URL; let select: Bool }
    private(set) var externalSubtitles: [ExternalSubtitle] = []
    private(set) var viewModes: [VideoViewMode] = []

    init(kind: PlaybackEngineKind = .mpv) { self.kind = kind }

    func emit(_ change: (inout PlaybackEngineState) -> Void) {
        var next = subject.value
        change(&next)
        subject.send(next)
    }

    /// What an engine reports as it runs a seek that ends at `seconds`.
    func land(at seconds: Double) {
        emit { $0.isSeeking = true; $0.time = nil }
        emit { $0.isSeeking = false; $0.playbackRestarts += 1; $0.time = seconds }
    }

    func attach(to container: UIView) {}
    func load(url: URL, startPosition: Double, headers: [String: String], subtitlesOff: Bool) {
        loads.append(Load(url: url, start: startPosition, headers: headers, subtitlesOff: subtitlesOff))
    }
    func play() { playCount += 1 }
    func pause() { pauseCount += 1 }
    func seek(to seconds: Double) { seeks.append(seconds) }
    func select(audioTrackID: Int?) { selectedAudio.append(audioTrackID) }
    func select(subtitleTrackID: Int?) { selectedSubtitle.append(subtitleTrackID) }
    func addExternalSubtitle(file: URL, title: String?, language: String?, select: Bool) {
        externalSubtitles.append(ExternalSubtitle(url: file, select: select))
    }
    func apply(viewMode: VideoViewMode) { viewModes.append(viewMode) }
    private(set) var subtitleLifts: [Bool] = []
    func liftSubtitles(_ lifted: Bool) { subtitleLifts.append(lifted) }
    func stop() { stopCount += 1 }
}
