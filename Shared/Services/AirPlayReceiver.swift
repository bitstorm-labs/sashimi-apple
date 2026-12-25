import AVFoundation
import Foundation
import Network

/// Which stream an AirPlay receiver is sent. The receiver fetches it from the
/// server itself, and nothing this app draws over the picture gets there, so
/// a subtitle is always burned into it.
enum ReceiverStream: String {
    /// What this device would play. For receivers known to take it.
    case full
    /// H.264 up to 1080p with stereo AAC, SDR, in TS segments, from a master
    /// without the scrub pictures. A TV with built-in AirPlay read the usual
    /// master and asked for nothing after it (#1199). Which part it can't
    /// read isn't known, so this has none of them: no fMP4, HEVC, E-AC-3 or
    /// image stream.
    case safe

    static let safeBitrate = 12_000_000
    static let safeWidth = 1920
    static let safeHeight = 1080

    /// Jellyfin's path of a master, asking for no `#EXT-X-IMAGE-STREAM-INF`.
    static func withoutImageStream(_ path: String) -> String {
        path + (path.contains("?") ? "&" : "?") + "enableTrickplay=false"
    }

    /// Whether a receiver of this model, as it names itself on the network,
    /// plays the full stream: an Apple TV or a Mac.
    static func takesFullStream(model: String?) -> Bool {
        guard let model else { return false }
        return ["AppleTV", "Mac", "iMac"].contains { model.hasPrefix($0) }
    }
}

/// What the player knows about the AirPlay receiver it plays on.
struct ReceiverPlayback {
    /// Nil while the video is on this device.
    var stream: ReceiverStream?
    /// `stream` is the answer, not the usual one while the receiver is still
    /// being looked up.
    var isChosen = false
    /// Even the safe stream didn't play: the video stays on this device until
    /// AirPlay is turned off.
    var isRefused = false
    /// The receiver has really played this kind of stream, so what goes wrong
    /// from here on is the usual trouble with a link or a server.
    var hasPlayed = false
    var playingSince: Date?

    /// Shorter than this isn't playing: a TV that gives up flickers first.
    static let provenAfter: TimeInterval = 5

    mutating func note(isPlaying: Bool, at now: Date = Date()) {
        if let playingSince, now.timeIntervalSince(playingSince) >= Self.provenAfter { hasPlayed = true }
        playingSince = isPlaying ? (playingSince ?? now) : nil
    }

    /// The caps a request carries: the ones it came with, but never more than
    /// the safe stream when that is what the receiver gets.
    func caps(bitrate: Int?, width: Int?, linkCap: Int) -> (bitrate: Int?, width: Int?) {
        guard stream == .safe else { return (bitrate, width) }
        return (
            min(bitrate ?? linkCap, ReceiverStream.safeBitrate),
            min(width ?? ReceiverStream.safeWidth, ReceiverStream.safeWidth)
        )
    }

    enum Step: Equatable {
        case send(ReceiverStream)
        case playHere
    }

    /// What to do about a failure on the receiver. Nil: the usual ladder,
    /// which only helps with a stream that has played there.
    func step(ladderIsUsedUp: Bool) -> Step? {
        guard let stream, !hasPlayed || ladderIsUsedUp else { return nil }
        return stream == .full ? .send(.safe) : .playHere
    }
}

/// The receiver this device's sound and video go to.
enum AirPlayReceiver {
    static func routeIsAirPlay() -> Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    /// AVFoundation doesn't say what the receiver is, but every receiver
    /// tells the network its model. No answer (not found in time, or the
    /// local network isn't allowed) counts as one to be careful with.
    static func takesFullStream() async -> Bool {
        #if os(iOS)
        let port = AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }
        guard let port else { return false }
        return ReceiverStream.takesFullStream(model: await model(portName: port.portName, portID: port.uid))
        #else
        return false
        #endif
    }

    /// Whether an advertised receiver is the audio session's port: by its
    /// device id, which the port's id contains, or by its name.
    static func isSame(portName: String, portID: String, serviceName: String, deviceID: String?) -> Bool {
        if let deviceID, !deviceID.isEmpty, portID.range(of: deviceID, options: .caseInsensitive) != nil { return true }
        return portName == serviceName
    }

    #if os(iOS)
    private static func model(portName: String, portID: String, within limit: Duration = .milliseconds(1500)) async -> String? {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: NWParameters())
        let (models, continuation) = AsyncStream<String>.makeStream()
        browser.browseResultsChangedHandler = { results, _ in
            for result in results {
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      isSame(portName: portName, portID: portID, serviceName: name, deviceID: record["deviceid"]),
                      let model = record["model"] else { continue }
                continuation.yield(model)
            }
        }
        browser.stateUpdateHandler = { state in
            switch state {
            case .failed, .waiting: continuation.finish()
            default: break
            }
        }
        browser.start(queue: .global(qos: .userInitiated))
        let timeout = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        defer {
            timeout.cancel()
            browser.cancel()
        }
        for await model in models { return model }
        return nil
    }
    #endif
}
