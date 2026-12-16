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

    private static let observed: [(String, mpv_format)] = [
        ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG),
        ("paused-for-cache", MPV_FORMAT_FLAG), ("seeking", MPV_FORMAT_FLAG), ("eof-reached", MPV_FORMAT_FLAG),
        ("track-list", MPV_FORMAT_STRING), ("chapter-list", MPV_FORMAT_STRING), ("aid", MPV_FORMAT_STRING),
        ("sid", MPV_FORMAT_STRING), ("video-params", MPV_FORMAT_STRING), ("container-fps", MPV_FORMAT_DOUBLE),
        ("hwdec-current", MPV_FORMAT_STRING), ("frame-drop-count", MPV_FORMAT_INT64),
    ]

    init(layer: CAMetalLayer) {
        self.layer = layer
        guard let handle = mpv_create() else {
            isReady = false
            return
        }
        var layerPointer = Unmanaged.passUnretained(layer).toOpaque()
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPointer)
        for (key, value) in [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"),
                             ("hwdec", "videotoolbox"), ("target-colorspace-hint", "yes"),
                             ("cache", "yes"), ("demuxer-max-bytes", "150MiB"), ("keep-open", "yes")] {
            mpv_set_option_string(handle, key, value)
        }
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            isReady = false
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
            guard handle != nil else { return }
            awaitingStart = true
            run(["change-list", "http-header-fields", "clr", ""])
            for header in headers {
                run(["change-list", "http-header-fields", "append", header])
            }
            let status = run(args)
            if status < 0 {
                awaitingStart = false
                onEvents?(generation, [.endFile(error: Self.errorString(status))])
            }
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
        var events: [MPVEvent] = []
        while let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            if event.event_id == MPV_EVENT_START_FILE {
                awaitingStart = false
                // `pause` is global and isn't re-sent per file, but the
                // engine's state was reset on load.
                events.append(.pause(readFlag("pause")))
                continue
            }
            guard !awaitingStart else { continue }
            events += decode(event)
        }
        if !events.isEmpty { onEvents?(generation, events) }
    }

    private func decode(_ event: mpv_event) -> [MPVEvent] {
        switch event.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let data = event.data else { return [] }
            let property = data.assumingMemoryBound(to: mpv_event_property.self).pointee
            guard let mapped = Self.decode(property) else { return [] }
            // After a seek lands mpv may not send a new time-pos (paused), so
            // read it once the seek is over.
            if mapped == .seeking(false) { return [mapped, .timePos(readDouble("time-pos"))] }
            return [mapped]
        case MPV_EVENT_FILE_LOADED:
            return [.fileLoaded]
        case MPV_EVENT_PLAYBACK_RESTART:
            return [.playbackRestart, .timePos(readDouble("time-pos"))]
        case MPV_EVENT_END_FILE:
            guard let data = event.data else { return [] }
            let info = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
            let failed = info.reason == MPV_END_FILE_REASON_ERROR
            return [.endFile(error: failed ? Self.errorString(info.error) : nil)]
        default:
            return []
        }
    }

    private func readDouble(_ name: String) -> Double? {
        guard let handle else { return nil }
        var value = 0.0
        return mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    /// False when the property can't be read.
    private func readFlag(_ name: String) -> Bool {
        guard let handle else { return false }
        var value: Int32 = 0
        return mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value) >= 0 && value != 0
    }

    private static func errorString(_ code: Int32) -> String {
        guard let cString = mpv_error_string(code) else { return "mpv error \(code)" }
        return String(cString: cString)
    }
}

// MARK: Property decoding

extension MPVCore {
    /// Maps one observed property change to an `MPVEvent`. A property that is
    /// unavailable (format `NONE`, e.g. `duration` before a file) maps to its
    /// "unknown" value.
    static func decode(_ property: mpv_event_property) -> MPVEvent? {
        let name = String(cString: property.name)
        let data = property.format == MPV_FORMAT_NONE ? nil : property.data
        let double = data.map { $0.load(as: Double.self) }
        let flag = data.map { $0.load(as: Int32.self) != 0 } ?? false
        let string = data.flatMap { $0.load(as: UnsafePointer<CChar>?.self) }.map { String(cString: $0) }
        switch name {
        case "time-pos": return .timePos(double)
        case "duration": return .duration(double)
        case "pause": return .pause(flag)
        case "paused-for-cache": return .pausedForCache(flag)
        case "seeking": return .seeking(flag)
        case "eof-reached": return .eofReached(flag)
        case "track-list": return .trackList(string ?? "[]")
        case "chapter-list": return .chapterList(string ?? "[]")
        case "aid": return .aid(string.flatMap { Int($0) })
        case "sid": return .sid(string.flatMap { Int($0) })
        case "video-params": return videoParams(fromJSON: string)
        case "container-fps": return .fps(double)
        case "hwdec-current": return .hwdecCurrent(string)
        case "frame-drop-count": return .frameDropCount(Int(data.map { $0.load(as: Int64.self) } ?? 0))
        default: return nil
        }
    }

    private static func videoParams(fromJSON json: String?) -> MPVEvent? {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let width = object["w"] as? Int, let height = object["h"] as? Int else { return nil }
        return .videoParams(width: width, height: height,
                            gamma: object["gamma"] as? String, primaries: object["primaries"] as? String)
    }
}
#endif
