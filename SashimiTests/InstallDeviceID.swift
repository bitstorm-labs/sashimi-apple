import Foundation
// Compiled into both test targets (project.yml lists it under
// SashimiMobileTests' sources too).
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

// The app has to say which device id it means everywhere, so that no place can
// be missed (#1109). Most tests don't care: for them, a server without an id of
// its own, which gets the install's.

extension JellyfinClient {
    init(serverURL: URL, accessToken: String, userId: String, bandwidthStore: BandwidthMeasurementStore = .shared) {
        self.init(serverURL: serverURL, accessToken: accessToken, userId: userId,
                  deviceId: Self.installDeviceId(), bandwidthStore: bandwidthStore)
    }

    func configure(serverURL: URL, accessToken: String? = nil, userId: String? = nil) {
        configure(serverURL: serverURL, accessToken: accessToken, userId: userId, deviceId: Self.installDeviceId())
    }

    nonisolated static func authorizationHeader(token: String?) -> String {
        authorizationHeader(token: token, deviceId: installDeviceId())
    }
}

extension ScopedJellyfinClients {
    static func client(serverID: String, url: URL, token: String, userId: String) -> JellyfinClient {
        client(serverID: serverID, url: url, token: token, userId: userId, deviceId: JellyfinClient.installDeviceId())
    }
}

#if !os(tvOS)
extension DownloadURLBuilder {
    static func downloadURL(itemId: String, quality: DownloadQuality, serverURL: URL?) -> URL? {
        downloadURL(itemId: itemId, quality: quality, serverURL: serverURL, deviceId: JellyfinClient.installDeviceId())
    }
}
#endif
