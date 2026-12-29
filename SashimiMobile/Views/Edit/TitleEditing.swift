import Combine
import Foundation

extension Notification.Name {
    /// Posted on the main actor after a title's details or pictures were
    /// changed on its server. `object` is the title's id.
    static let sashimiTitleDidChange = Notification.Name("sashimiTitleDidChange")
}

/// The title an administrator edits, on its own server and for as long as they
/// are signed in to it: nothing is changed for whoever signs in meanwhile.
@MainActor
struct TitleEditing {
    /// Tied to the title's server, whatever becomes active later.
    let client: JellyfinClient
    /// For its pictures.
    let serverID: String?
    let isStillHere: () -> Bool
    /// The server says they are no administrator any more.
    let wasRefused: () -> Void

    /// Nil when the title's server (nil: the active one) isn't the one whose
    /// administrator is signed in.
    init?(serverID: String?) {
        let session = SessionManager.shared
        guard session.isAdministrator, let active = session.activeServerId, serverID == nil || serverID == active,
              let client = session.makeClient(for: active) else { return nil }
        let identity = session.editingIdentity
        self.init(
            client: client, serverID: active,
            isStillHere: { session.editingIdentity == identity },
            wasRefused: { session.noteAdministratorRefused(session: identity) }
        )
    }

    init(client: JellyfinClient, serverID: String?, isStillHere: @escaping () -> Bool, wasRefused: @escaping () -> Void) {
        self.client = client
        self.serverID = serverID
        self.isStillHere = isStillHere
        self.wasRefused = wasRefused
    }

    /// Somebody else has signed in.
    struct IsOver: Error {}

    /// The client, asked for before each request.
    func here() throws -> JellyfinClient {
        guard isStillHere() else { throw IsOver() }
        return client
    }

    /// Why something failed, in words.
    func reason(_ error: Error) -> String {
        if case JellyfinError.httpError(statusCode: 403) = error { wasRefused() }
        return error.localizedDescription
    }
}

/// Something that failed: what, and why.
struct EditFailure: Equatable {
    let title: String
    let reason: String
}

/// Edit Metadata: a title's details, for an administrator to change.
@MainActor
final class EditMetadataModel: ObservableObject {
    /// Lists of short words, with a field each to add one more.
    enum Words: CaseIterable { case genres, tags, studios }

    /// As the server had it when the page opened. Nil until it has answered.
    @Published private(set) var before: TitleEdit?
    @Published var edit: TitleEdit?
    /// Words that are typed, but not added yet.
    @Published var typed: [Words: String] = [:]
    @Published private(set) var loadFailure: String?
    @Published private(set) var isSaving = false
    @Published var saveFailure: EditFailure?
    /// Saved, or somebody else has signed in: the page closes.
    @Published private(set) var isDone = false

    private let itemID: String
    private let editing: TitleEditing

    init(itemID: String, editing: TitleEditing) {
        self.itemID = itemID
        self.editing = editing
    }

    var isChanged: Bool { isEdited || typed.values.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
    var canSave: Bool {
        guard let before, let edit else { return false }
        return isChanged && !isSaving && edit.isValid(since: before)
    }

    private var isEdited: Bool {
        guard let before, let edit else { return false }
        return edit.isChanged(since: before)
    }

    func load() async {
        guard before == nil else { return }
        loadFailure = nil
        do {
            let found = TitleEdit(try await current())
            before = found
            edit = found
        } catch is TitleEditing.IsOver {
            isDone = true
        } catch is CancellationError {
            // The page has closed.
        } catch {
            loadFailure = editing.reason(error)
        }
    }

    /// Adds what is typed to its list, unless it is there.
    func addTyped(_ words: Words) {
        let word = (typed[words] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        typed[words] = nil
        guard !word.isEmpty, let list = edit?[words],
              !list.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else { return }
        edit?[words].append(word)
    }

    /// Not called off when the page closes: that would leave open whether the
    /// changes have arrived.
    @discardableResult
    func save() -> Task<Void, Never>? {
        guard canSave else { return nil }
        Words.allCases.forEach(addTyped)
        guard let before, let edit else { return nil }
        // What was typed was there already.
        guard isEdited else {
            isDone = true
            return nil
        }
        isSaving = true
        saveFailure = nil
        return Task {
            defer { isSaving = false }
            var isSent = false
            do {
                // Asked for again: what has changed there since the page
                // opened stays, unless it was changed here too.
                let item = edit.applied(to: try await current(), since: before)
                let body = try JSONEncoder().encode(item)
                let client = try editing.here()
                isSent = true
                try await client.updateItem(itemId: itemID, item: body)
                NotificationCenter.default.post(name: .sashimiTitleDidChange, object: itemID)
                isDone = true
            } catch is TitleEditing.IsOver {
                isDone = true
            } catch {
                // It may have been saved, with only the answer lost.
                if isSent { NotificationCenter.default.post(name: .sashimiTitleDidChange, object: itemID) }
                saveFailure = EditFailure(title: String(localized: "Couldn't Save Your Changes"), reason: editing.reason(error))
            }
        }
    }

    private func current() async throws -> [String: JSONValue] {
        let data = try await editing.here().getItemToEdit(itemId: itemID)
        guard let item = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { throw JellyfinError.decodingError }
        return item
    }
}

extension TitleEdit {
    subscript(_ words: EditMetadataModel.Words) -> [String] {
        get {
            switch words {
            case .genres: return genres
            case .tags: return tags
            case .studios: return studios
            }
        }
        set {
            switch words {
            case .genres: genres = newValue
            case .tags: tags = newValue
            case .studios: studios = newValue
            }
        }
    }
}
