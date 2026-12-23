import Foundation

/// Counts how often a server refused a position saved on this device, so that
/// one it never accepts is given up instead of being sent forever (#1148).
enum OfflineProgressRefusals {
    private struct Refusal: Codable {
        let positionTicks: Int64
        var count: Int
        var lastCounted: Date
    }

    private static let defaultsKey = "offlineProgressRefusals"
    static let limit = 3
    /// An account may be shut out for a while only, so tries in quick
    /// succession count as one.
    static let interval: TimeInterval = 60 * 60

    /// Whether to give up after this error. At once if the server doesn't
    /// have the title (404), and after `limit` other refusals. Being signed
    /// out, a timeout, too many requests and a server's own errors pass.
    static func isFinal(_ error: Error, recordID: String, positionTicks: Int64, now: Date = Date()) -> Bool {
        guard case JellyfinError.httpError(let status) = error,
              (400..<500).contains(status), ![401, 408, 429].contains(status) else { return false }
        if status == 404 { return true }

        var all = refusals
        var refusal = all[recordID].flatMap { $0.positionTicks == positionTicks ? $0 : nil }
            ?? Refusal(positionTicks: positionTicks, count: 0, lastCounted: .distantPast)
        guard abs(now.timeIntervalSince(refusal.lastCounted)) >= interval else { return false }
        refusal.count += 1
        refusal.lastCounted = now
        all[recordID] = refusal
        refusals = all
        return refusal.count >= limit
    }

    static func forget(recordID: String) {
        guard refusals[recordID] != nil else { return }
        refusals[recordID] = nil
    }

    static func clearAll() { UserDefaults.standard.removeObject(forKey: defaultsKey) }

    private static var refusals: [String: Refusal] {
        get {
            UserDefaults.standard.data(forKey: defaultsKey)
                .flatMap { try? JSONDecoder().decode([String: Refusal].self, from: $0) } ?? [:]
        }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: defaultsKey) }
    }
}
