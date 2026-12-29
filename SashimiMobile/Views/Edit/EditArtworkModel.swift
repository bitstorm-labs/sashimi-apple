import Foundation

/// The kinds of pictures an administrator can choose for a title.
enum ArtworkKind: Hashable {
    case poster, still, backdrop, logo, thumbnail, banner

    static func kinds(of type: ItemType?) -> [ArtworkKind] {
        switch type {
        case .episode: return [.still]
        case .video: return [.still, .backdrop]
        case .season: return [.poster, .backdrop, .thumbnail, .banner]
        default: return [.poster, .backdrop, .logo, .thumbnail, .banner]
        }
    }

    /// Jellyfin's name for it.
    var type: String {
        switch self {
        case .poster, .still: return "Primary"
        case .backdrop: return "Backdrop"
        case .logo: return "Logo"
        case .thumbnail: return "Thumb"
        case .banner: return "Banner"
        }
    }

    var title: String {
        switch self {
        case .poster: return String(localized: "Poster")
        case .still: return String(localized: "Picture")
        case .backdrop: return String(localized: "Backdrops")
        case .logo: return String(localized: "Logo")
        case .thumbnail: return String(localized: "Thumbnail")
        case .banner: return String(localized: "Banner")
        }
    }

    /// Width by height, as most of them are.
    var aspect: CGFloat {
        switch self {
        case .poster: return 2 / 3
        case .still, .backdrop, .thumbnail: return 16 / 9
        case .logo: return 2.6
        case .banner: return 5.4
        }
    }

    /// A title can have several of these; of the others a new one takes the
    /// old one's place.
    var isAdded: Bool { self == .backdrop }
}

/// What the server's providers have of one kind.
struct ArtworkOffers: Equatable {
    let kind: ArtworkKind
    var allLanguages = false
    /// Nil while they are on their way.
    var found: [OfferedArtwork]?
    var failure: String?
}

/// Edit Artwork: a title's pictures, for an administrator to change.
@MainActor
final class EditArtworkModel: ObservableObject {
    /// Nil until the server has answered.
    @Published private(set) var images: [TitleArtwork]?
    @Published private(set) var loadFailure: String?
    @Published private(set) var offers: ArtworkOffers?
    /// The server is putting a picture in, or taking one away.
    @Published private(set) var isBusy = false
    @Published var failure: EditFailure?
    /// Somebody else has signed in: the page closes.
    @Published private(set) var isOver = false

    private let itemID: String
    private let editing: TitleEditing
    private var asking: Task<Void, Never>?

    init(itemID: String, editing: TitleEditing) {
        self.itemID = itemID
        self.editing = editing
    }

    var serverID: String? { editing.serverID }

    func imageURL(_ image: TitleArtwork, maxWidth: Int) -> URL? {
        let place = image.index.flatMap { $0 > 0 ? "/\($0)" : nil } ?? ""
        return editing.client.syncImageURL(itemId: itemID, imageType: image.type + place, maxWidth: maxWidth, tag: image.tag)
    }

    /// One that fails leaves no pictures: those there were may have changed.
    func load() async {
        loadFailure = nil
        do {
            images = try await editing.here().getArtwork(itemId: itemID)
        } catch {
            loadFailure = reason(error)
            if loadFailure != nil { images = nil }
        }
    }

    @discardableResult
    func choose(_ kind: ArtworkKind, allLanguages: Bool = false) -> Task<Void, Never> {
        asking?.cancel()
        offers = ArtworkOffers(kind: kind, allLanguages: allLanguages)
        let task = Task {
            do {
                let found = try await editing.here().getOfferedArtwork(itemId: itemID, type: kind.type, allLanguages: allLanguages)
                guard !Task.isCancelled else { return }
                offers?.found = found.filter { $0.url != nil }
            } catch {
                guard !Task.isCancelled else { return }
                offers?.failure = reason(error)
            }
        }
        asking = task
        return task
    }

    func closeOffers() {
        asking?.cancel()
        offers = nil
    }

    @discardableResult
    func use(_ offer: OfferedArtwork, as kind: ArtworkKind) -> Task<Void, Never>? {
        guard let url = offer.url else { return nil }
        return change(String(localized: "Couldn't Use That Picture")) { [self] _ in
            try await editing.here().useArtwork(itemId: itemID, type: kind.type, url: url)
            closeOffers()
        }
    }

    /// The server goes by a picture's place alone, and another may be there
    /// by now: it is looked for among those there are then.
    @discardableResult
    func delete(_ image: TitleArtwork) -> Task<Void, Never>? {
        change(String(localized: "Couldn't Delete the Picture")) { [self] now in
            guard let found = now.first(where: { $0.type == image.type && $0.tag == image.tag && ($0.tag != nil || $0.index == image.index) }) else { return }
            try await editing.here().deleteArtwork(itemId: itemID, artwork: found)
        }
    }

    /// One at a time, and not called off when the page closes. `work` gets the
    /// pictures there are now. They are read first, in any case: a read gives
    /// up soon without a network, and a change only after minutes.
    private func change(_ failed: String, _ work: @escaping ([TitleArtwork]) async throws -> Void) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        isBusy = true
        failure = nil
        return Task {
            defer { isBusy = false }
            let now: [TitleArtwork]
            do {
                now = try await editing.here().getArtwork(itemId: itemID)
            } catch {
                // Nothing was sent, so nothing has changed.
                self.failure = reason(error).map { EditFailure(title: failed, reason: $0) }
                return
            }
            var failure: EditFailure?
            do {
                try await work(now)
            } catch {
                failure = reason(error).map { EditFailure(title: failed, reason: $0) }
            }
            guard !isOver else { return }
            // Also after a failure: it may have been done, with only the
            // answer lost.
            UntaggedPictures.forget(itemID: itemID, client: editing.client)
            await load()
            NotificationCenter.default.post(name: .sashimiTitleDidChange, object: itemID)
            self.failure = failure
        }
    }

    private func reason(_ error: Error) -> String? {
        if error is TitleEditing.IsOver {
            isOver = true
            return nil
        }
        return error is CancellationError ? nil : editing.reason(error)
    }
}
