#if os(tvOS)
import AVFAudio

/// Reopens mpv's audio output when sound moves to another device mid-play
/// (AirPods connected, a receiver switched off).
///
/// mpv asks the audio session for the route's channel count only when it
/// opens its output, and does its downmix to match. Its tvOS output does not
/// watch the route, so a 5.1 title opened on a receiver went on sending six
/// channels to stereo headphones, where nothing mixes the centre channel (the
/// dialogue) into left and right. `ao-reload` opens it again for the new
/// device. Stereo and mono sources sound the same either way: left alone.
@MainActor
final class MPVAudioRouteMonitor {
    struct Output: Equatable {
        let type: String
        let id: String

        static var current: [Output] {
            AVAudioSession.sharedInstance().currentRoute.outputs.map { Output(type: $0.portType.rawValue, id: $0.uid) }
        }
    }

    private let outputs: @MainActor () -> [Output]
    private let sourceChannels: @MainActor () -> Int?
    private let reload: @MainActor () -> Void
    private let center: NotificationCenter
    /// The devices sound went to when last looked.
    private var known: [Output]
    private var observer: NSObjectProtocol?

    init(
        center: NotificationCenter = .default,
        outputs: @escaping @MainActor () -> [Output] = { Output.current },
        sourceChannels: @escaping @MainActor () -> Int?,
        reload: @escaping @MainActor () -> Void
    ) {
        self.center = center
        self.outputs = outputs
        self.sourceChannels = sourceChannels
        self.reload = reload
        known = outputs()
        observer = center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.routeChanged() }
        }
    }

    deinit {
        if let observer { center.removeObserver(observer) }
    }

    /// The notification also comes for a new category or channel count, both
    /// of which mpv sets while opening its output: only another device counts,
    /// or the reload would start itself again.
    private func routeChanged() {
        let now = outputs()
        // Between two devices there can be a moment with none.
        guard !now.isEmpty, now != known else { return }
        known = now
        if (sourceChannels() ?? 0) > 2 { reload() }
    }
}
#endif
