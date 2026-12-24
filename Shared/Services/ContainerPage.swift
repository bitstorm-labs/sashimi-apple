import Foundation

/// Which page an item opens (#1160). A collection, folder or playlist used to
/// open a title page, whose Play could only fail and which didn't list what is
/// inside.
enum ContainerPage: Equatable {
    /// The My Lists page.
    case list(SharedList)
    /// What is inside it, in the list page's layout.
    case contents
    /// An ordinary title page.
    case title

    /// `isActiveServer`: the My Lists page only knows the active server, so
    /// another saved server's playlist shows its contents alone.
    static func page(for item: BaseItemDto, isActiveServer: Bool, capabilities: ServerCapabilities) -> ContainerPage {
        guard item.type?.opensItsContents == true else { return .title }
        guard item.type == .playlist, isActiveServer, capabilities.lists else { return .contents }
        // Who made it and whether it's public come with the page's own load.
        return .list(SharedList(id: item.id, name: item.name, ownerId: nil, isPublic: false, imageTag: item.imageTags?["Primary"]))
    }

    @MainActor
    static func page(for item: BaseItemDto, serverID: String?, session: SessionManager = .shared) -> ContainerPage {
        page(
            for: item,
            isActiveServer: serverID == nil || serverID == session.activeServerId,
            capabilities: session.capabilities(forServerID: serverID)
        )
    }

    /// The item the page's Spotlight shows: the last one picked, else the
    /// first that isn't itself a folder, so there is something to play.
    static func spotlight(in items: [BaseItemDto], pickedId: String?) -> BaseItemDto? {
        items.first { $0.id == pickedId } ?? items.first { $0.type?.opensItsContents != true } ?? items.first
    }

    /// Over the Spotlight: "Holidays · 12 items". The name alone while
    /// `count` isn't known: loading, or the load failed.
    static func eyebrow(name: String, count: Int?) -> String {
        [name, count.map { $0 == 1 ? String(localized: "1 item") : String(localized: "\($0) items") } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static let goneMessage = String(localized: "This is no longer on the server.")
}
