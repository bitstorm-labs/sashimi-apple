import SwiftUI

/// What VoiceOver says for an episode's card or row (#943). It watches the
/// downloads: the card's own mark for a finished one isn't read by itself.
private struct EpisodeSpokenLabel: ViewModifier {
    let episode: BaseItemDto
    let isYouTube: Bool
    let isCurrent: Bool
    let serverID: String?
    let isWaitingToSync: Bool
    @ObservedObject private var downloads = DownloadManager.shared

    func body(content: Content) -> some View {
        content.accessibilityLabel(SpokenText.episodeCard(
            episode,
            isYouTube: isYouTube,
            isCurrent: isCurrent,
            showsDate: true,
            isDownloaded: downloads.isDownloaded(itemId: episode.id, serverID: serverID),
            isWaitingToSync: isWaitingToSync
        ))
    }
}

extension View {
    func episodeSpokenLabel(
        _ episode: BaseItemDto, isYouTube: Bool, isCurrent: Bool, serverID: String?, isWaitingToSync: Bool = false
    ) -> some View {
        modifier(EpisodeSpokenLabel(
            episode: episode, isYouTube: isYouTube, isCurrent: isCurrent, serverID: serverID, isWaitingToSync: isWaitingToSync
        ))
    }
}
