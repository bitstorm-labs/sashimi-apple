#if os(tvOS) && canImport(Libmpv)
import Foundation
import Libmpv
import QuartzCore

/// Owns the libmpv handle. After `init` every libmpv call runs on one private
/// serial queue, so the handle is never used concurrently and the blocking
/// `mpv_terminate_destroy` never runs on the main thread.
///
/// Lifetime: the wakeup callback's context is this object, retained once in
/// `init` and released on the queue only after the callback is cleared and
/// the handle destroyed, so the context can't dangle. The render layer (mpv's
/// `wid`) is held until the same point, so mpv never draws into a freed
/// layer even when the engine is gone before the queue drains.
final class MPVCore: @unchecked Sendable {
    /// Decoded events with the load generation they belong to. Set once by
    /// the owner before any event can arrive; called on the private queue.
    var onEvents: ((_ generation: Int, _ events: [MPVEvent]) -> Void)?
    /// False when libmpv failed to create or initialize; every call is then
    /// a no-op.
    let isReady: Bool

    private let queue = DispatchQueue(label: "sashimi.mpv.core", qos: .userInitiated)
    // Confined to `queue` after init.
    private var handle: OpaquePointer?
    private var layer: CAMetalLayer?
    private var generation = 0
    /// True between a `loadfile` and its `start-file`: events still in flight
    /// for the replaced file are dropped so they can't leak into the new one.
    private var awaitingStart = false
    /// This load's `http-header-fields`, by header name, in the order set.
    private var headerFields = MPVHeaderFields()
    /// Keeps the per-frame properties to ~10 Hz (`MPVEventThrottle`).
    private var throttle = MPVEventThrottle()
    private var flushScheduled = false

    private static let observed: [(String, mpv_format)] = [
        ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG),
        ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG), ("eof-reached", MPV_FORMAT_FLAG),
        ("track-list", MPV_FORMAT_STRING), ("chapter-list", MPV_FORMAT_STRING), ("aid", MPV_FORMAT_STRING),
        ("sid", MPV_FORMAT_STRING), ("video-params", MPV_FORMAT_STRING), ("container-fps", MPV_FORMAT_DOUBLE),
        ("hwdec-current", MPV_FORMAT_STRING), ("frame-drop-count", MPV_FORMAT_INT64),
        ("audio-params", MPV_FORMAT_STRING), ("audio-out-params", MPV_FORMAT_STRING),
        ("video-target-params", MPV_FORMAT_STRING),
    ]

    init(layer: CAMetalLayer) {
        self.layer = layer
        guard let handle = mpv_create() else {
            isReady = false
            return
        }
        // No audio options on purpose (#1022). The default `audio-channels`
        // opens the route's own layout and downmixes for a stereo one. That
        // downmix keeps dialogue at its level and may clip a very loud scene;
        // `audio-normalize-downmix=yes` never clips but is about 8 dB quieter,
        // which is what Plex's downmix had to be boosted for (PlexClient.audioBoost).
        var layerPointer = Unmanaged.passUnretained(layer).toOpaque()
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPointer)
        for (key, value) in [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"),
                             ("hwdec", "videotoolbox"), ("target-colorspace-hint", "yes"),
                             ("cache", "yes"), ("demuxer-max-bytes", "150MiB"), ("keep-open", "yes"),
                             // mpv's default is "no": any certificate would do. Each load
                             // sets this host's CA file (MPVTLS); none means https fails.
                             ("tls-verify", "yes")] {
            mpv_set_option_string(handle, key, value)
        }
        guard mpv_initialize(handle) >= 0 else {
            isReady = false
            // Destroying can block; never on the main thread.
            queue.async { mpv_terminate_destroy(handle) }
            return
        }
        for (name, format) in Self.observed {
            mpv_observe_property(handle, 0, name, format)
        }
        self.handle = handle
        isReady = true
    }

    /// Starts event delivery. Call once, after `onEvents` is set.
    func start() {
        guard isReady else { return }
        queue.async { [self] in
            guard let handle else { return }
            let context = Unmanaged.passRetained(self).toOpaque()
            mpv_set_wakeup_callback(handle, { context in
                guard let context else { return }
                let core = Unmanaged<MPVCore>.fromOpaque(context).takeUnretainedValue()
                core.queue.async { core.drain() }
            }, context)
            drain()
        }
    }

    /// Replaces the current file. Headers go in one per `change-list append`
    /// because Jellyfin's Authorization value contains commas, which the
    /// comma-separated list form would split.
    func load(_ args: [String], headers: [String]) {
        queue.async { [self] in
            generation += 1
            throttle.reset()
            guard handle != nil else { return }
            awaitingStart = true
            headerFields = MPVHeaderFields()
            headerFields.merge(headers)
            writeHeaders()
            let status = run(args)
            if status < 0 {
                awaitingStart = false
                onEvents?(generation, [.endFile(error: Self.errorString(status))])
            }
        }
    }

    /// Rewrites mpv's list from `headerFields`, one `append` per line. On `queue`.
    private func writeHeaders() {
        run(["change-list", "http-header-fields", "clr", ""])
        for line in headerFields.lines {
            run(["change-list", "http-header-fields", "append", line])
        }
    }

    func command(_ args: [String]) {
        queue.async { [self] in run(args) }
    }

    func setProperty(_ name: String, _ value: String) {
        queue.async { [self] in
            guard let handle else { return }
            mpv_set_property_string(handle, name, value)
        }
    }

    /// Idempotent. Clears the wakeup callback, destroys the handle and drops
    /// the render layer, all off the main thread.
    func shutdown() {
        queue.async { [self] in
            guard let handle else { return }
            self.handle = nil
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
            Unmanaged.passUnretained(self).release()
            // CALayer is released on the main thread.
            let layer = self.layer
            self.layer = nil
            DispatchQueue.main.async { withExtendedLifetime(layer) {} }
        }
    }

    @discardableResult
    private func run(_ args: [String]) -> Int32 {
        guard let handle else { return MPV_ERROR_UNINITIALIZED.rawValue }
        var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
        defer { cargs.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        return mpv_command(handle, &cargs)
    }

    // MARK: Event loop (on `queue`)

    private func drain() {
        guard let handle else { return }
        var decoded: [(event: MPVEvent, throttle: Bool)] = []
        while let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            if event.event_id == MPV_EVENT_START_FILE {
                awaitingStart = false
                continue
            }
            guard !awaitingStart else { continue }
            decoded += decode(event)
        }
        let events = throttle.admit(decoded, now: Self.now())
        if !events.isEmpty { onEvents?(generation, events) }
        scheduleThrottleFlush()
    }

    /// Lets out what the throttle still holds once its window closes, so the
    /// last position before mpv goes quiet (a pause) still arrives. On `queue`.
    private func scheduleThrottleFlush() {
        guard throttle.isHolding, !flushScheduled else { return }
        flushScheduled = true
        let delay = max(throttle.nextRelease - Self.now(), 0)
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            flushScheduled = false
            guard handle != nil else { return }
            let events = throttle.flush(now: Self.now())
            if !events.isEmpty { onEvents?(generation, events) }
            scheduleThrottleFlush()
        }
    }

    private static func now() -> TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    /// Property changes are throttled; the position read on purpose (a seek
    /// landing, the first frame) and every other event pass straight through.
    private func decode(_ event: mpv_event) -> [(event: MPVEvent, throttle: Bool)] {
        switch event.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let data = event.data else { return [] }
            let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
            guard let mapped = Self.decode(property) else { return [] }
            // After a seek lands mpv may not send a new time-pos (paused), so
            // read it once the seek is over.
            if mapped == .seeking(false) { return [(mapped, false), (.timePos(readDouble("time-pos")), false)] }
            return [(mapped, true)]
        case MPV_EVENT_FILE_LOADED:
            // The engine's state was reset on load, and mpv doesn't re-send a
            // property whose value matches the last one it delivered (pause,
            // or the same track list on the next episode), so read them all.
            return ([.fileLoaded] + snapshot()).map { ($0, false) }
        case MPV_EVENT_PLAYBACK_RESTART:
            return [(.playbackRestart, false), (.timePos(readDouble("time-pos")), false)]
        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return [] }
            let info = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            return Self.endFileEvent(reason: info.reason, error: info.error).map { [($0, false)] } ?? []
        default:
            return []
        }
    }

    private func readDouble(_ name: String) -> Double? {
        guard let handle else { return nil }
        var value = 0.0
        return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    /// Every observed property, read now and decoded like a change event.
    private func snapshot() -> [MPVEvent] {
        Self.observed.compactMap { name, format in Self.event(name: name, value: read(name, format)) }
    }

    private func read(_ name: String, _ format: mpv_format) -> MPVPropertyValue {
        guard let handle else { return .none }
        switch format {
        case MPV_FORMAT_DOUBLE:
            var value = 0.0
            return mpv_get_property(handle, name, format, &value) >= 0 ? .double(value) : .none
        case MPV_FORMAT_FLAG:
            var value: Int32 = 0
            return mpv_get_property(handle, name, format, &value) >= 0 ? .flag(value != 0) : .none
        case MPV_FORMAT_INT64:
            var value: Int64 = 0
            return mpv_get_property(handle, name, format, &value) >= 0 ? .int64(value) : .none
        case MPV_FORMAT_STRING:
            guard let cString = mpv_get_property_string(handle, name) else { return .none }
            defer { mpv_free(cString) }
            return .string(String(cString: cString))
        default:
            return .none
        }
    }

    static func errorString(_ code: Int32) -> String {
        guard let cString = mpv_error_string(code) else { return "mpv error \(code)" }
        return String(cString: cString)
    }
}

// MARK: Property decoding

/// One property payload, read as the type its `mpv_format` names.
enum MPVPropertyValue: Equatable {
    case none, double(Double), flag(Bool), int64(Int64), string(String)

    /// The payload when it has this type, else nil (or false).
    var double: Double? { if case .double(let number) = self { return number }; return nil }
    var flag: Bool { if case .flag(let on) = self { return on }; return false }
    var int64: Int64? { if case .int64(let number) = self { return number }; return nil }
    var string: String? { if case .string(let text) = self { return text }; return nil }
}

extension MPVCore {
    /// Maps one observed property change to an `MPVEvent`. The payload is
    /// read only as the type `format` says (a DOUBLE read as a `char *`
    /// crashes). An unavailable property (format `NONE`, e.g. `duration`
    /// before a file) or a mismatched format maps to its "unknown" value.
    static func decode(_ property: mpv_event_property) -> MPVEvent? {
        event(name: String(cString: property.name), value: value(format: property.format, data: property.data))
    }

    static func value(format: mpv_format, data: UnsafeMutableRawPointer?) -> MPVPropertyValue {
        guard let data else { return .none }
        switch format {
        case MPV_FORMAT_DOUBLE: return .double(data.load(as: Double.self))
        case MPV_FORMAT_FLAG: return .flag(data.load(as: Int32.self) != 0)
        case MPV_FORMAT_INT64: return .int64(data.load(as: Int64.self))
        case MPV_FORMAT_STRING:
            guard let cString = data.load(as: UnsafePointer<CChar>?.self) else { return .none }
            return .string(String(cString: cString))
        default: return .none
        }
    }

    static func event(name: String, value: MPVPropertyValue) -> MPVEvent? {
        propertyEvents[name]?(value)
    }

    private static let propertyEvents: [String: (MPVPropertyValue) -> MPVEvent?] = [
        "time-pos": { .timePos($0.double) },
        "duration": { .duration($0.double) },
        "pause": { .pause($0.flag) },
        "paused-for-cache": { .pausedForCache($0.flag) },
        "seeking": { .seeking($0.flag) },
        "eof-reached": { .eofReached($0.flag) },
        "track-list": { .trackList($0.string ?? "[]") },
        "chapter-list": { .chapterList($0.string ?? "[]") },
        "aid": { .aid($0.string.flatMap { Int($0) }) },
        "sid": { .sid($0.string.flatMap { Int($0) }) },
        "video-params": { videoParams(fromJSON: $0.string) },
        "video-target-params": { .videoOutput(transfer: outputTransfer(fromJSON: $0.string)) },
        "container-fps": { .fps($0.double) },
        "hwdec-current": { .hwdecCurrent($0.string) },
        "frame-drop-count": { .frameDropCount($0.int64.map { Int($0) } ?? 0) },
        "audio-params": { .audioInput(audioLayout(fromJSON: $0.string)) },
        "audio-out-params": { .audioOutput(audioLayout(fromJSON: $0.string)) },
    ]

    /// EOF and STOP end a file normally and ERROR carries mpv's message. QUIT
    /// (the core shutting down) and REDIRECT (a playlist/redirect expanding
    /// into new entries) neither finish nor fail the item, so they map to
    /// nothing.
    static func endFileEvent(reason: mpv_end_file_reason, error: Int32) -> MPVEvent? {
        switch reason {
        case MPV_END_FILE_REASON_ERROR: return .endFile(error: errorString(error))
        case MPV_END_FILE_REASON_EOF, MPV_END_FILE_REASON_STOP: return .endFile(error: nil)
        default: return nil
        }
    }

    static func audioLayout(fromJSON json: String?) -> EngineAudioLayout? {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let count = object["channel-count"] as? Int, let name = object["channels"] as? String else { return nil }
        return EngineAudioLayout(channels: count, name: name)
    }

    static func outputTransfer(fromJSON json: String?) -> String? {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["gamma"] as? String
    }

    static func videoParams(fromJSON json: String?) -> MPVEvent? {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let width = object["w"] as? Int, let height = object["h"] as? Int else { return nil }
        return .videoParams(width: width, height: height,
                            gamma: object["gamma"] as? String, primaries: object["primaries"] as? String)
    }
}
#endif
