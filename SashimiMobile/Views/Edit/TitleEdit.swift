import Foundation

/// What a metadata refresh leaves alone when it is locked, by Jellyfin's
/// names. It has more; those are kept as they are.
enum LockableField: String {
    case name = "Name"
    case overview = "Overview"
    case officialRating = "OfficialRating"
    case genres = "Genres"
    case tags = "Tags"
    case studios = "Studios"
    case cast = "Cast"
}

struct EditedPerson: Equatable {
    var name: String
    var role: String
    /// Jellyfin's PersonKind: "Actor", "Director"…
    var type: String
    /// The person as the server sent it, with what isn't shown here. Empty
    /// for somebody new.
    var asSent: [String: JSONValue] = [:]
}

/// A title's details as an administrator edits them: numbers and dates as
/// they are typed.
struct TitleEdit: Equatable {
    var name: String
    var sortName: String
    var originalTitle: String
    var tagline: String
    var overview: String
    var year: String
    /// 2014-05-01
    var premiereDate: String
    var communityRating: String
    var officialRating: String
    var genres: [String]
    var tags: [String]
    var studios: [String]
    var people: [EditedPerson]
    /// By Jellyfin's names: "Tmdb" to "603".
    var providerIDs: [String: String]
    var lockedFields: [String]
    /// Nothing in it may be changed by a refresh.
    var isLocked: Bool

    init(_ item: [String: JSONValue]) {
        func text(_ field: String) -> String { item[field]?.text ?? "" }
        func strings(_ field: String) -> [String] { item[field]?.strings ?? [] }
        name = text("Name")
        sortName = text("ForcedSortName")
        originalTitle = text("OriginalTitle")
        tagline = strings("Taglines").first ?? ""
        overview = text("Overview")
        year = text("ProductionYear")
        premiereDate = String(text("PremiereDate").prefix(10))
        communityRating = text("CommunityRating")
        officialRating = text("OfficialRating")
        genres = strings("Genres")
        tags = strings("Tags")
        studios = (item["Studios"]?.values ?? []).compactMap { $0.fields["Name"]?.text }
        people = (item["People"]?.values ?? []).map(\.fields).map {
            EditedPerson(name: $0["Name"]?.text ?? "", role: $0["Role"]?.text ?? "", type: $0["Type"]?.text ?? "", asSent: $0)
        }
        providerIDs = (item["ProviderIds"]?.fields ?? [:]).mapValues(\.text)
        lockedFields = strings("LockedFields")
        isLocked = item["LockData"] == .bool(true)
    }

    func isLocked(_ field: LockableField) -> Bool { lockedFields.contains(field.rawValue) }

    mutating func toggleLock(_ field: LockableField) {
        if isLocked(field) {
            lockedFields.removeAll { $0 == field.rawValue }
        } else {
            lockedFields.append(field.rawValue)
        }
    }

    // MARK: - What can be saved

    var isNameMissing: Bool { name.trimmed.isEmpty }

    /// What the server had already is no mistake made here: it stays.
    func isYearWrong(since before: TitleEdit) -> Bool {
        year.trimmed != before.year && !year.trimmed.isEmpty && !(Int(year.trimmed).map { (1000...9999).contains($0) } ?? false)
    }

    func isRatingWrong(since before: TitleEdit) -> Bool {
        communityRating.trimmed != before.communityRating && !communityRating.trimmed.isEmpty
            && !(rating.map { (0...10).contains($0) } ?? false)
    }

    func isValid(since before: TitleEdit) -> Bool {
        !isNameMissing && !isYearWrong(since: before) && !isRatingWrong(since: before)
    }

    /// Whether anything was changed. A lock switched on and off again, or an
    /// ID typed and deleted, is no change.
    func isChanged(since before: TitleEdit) -> Bool { settled != before.settled }

    private var settled: TitleEdit {
        var edit = self
        for field in [\TitleEdit.name, \.sortName, \.originalTitle, \.tagline, \.overview, \.year, \.communityRating, \.officialRating] {
            edit[keyPath: field] = edit[keyPath: field].trimmed
        }
        edit.providerIDs = providerIDs.mapValues(\.trimmed).filter { !$0.value.isEmpty }
        edit.lockedFields.sort()
        return edit
    }

    private var rating: Double? { Double(communityRating.trimmed.replacingOccurrences(of: ",", with: ".")) }

    // MARK: - What is sent

    /// Said about a title, but not a part of its details: the files and how
    /// far somebody is.
    private static let notDetails = ["MediaSources", "MediaStreams", "Chapters", "Trickplay", "UserData"]

    /// What to send: `current`, the title as the server has it now, with what
    /// differs from `before` put in. The server replaces a title with what it
    /// gets, so all the rest has to go back as it came, but for the lists it
    /// leaves alone when they are missing.
    func applied(to current: [String: JSONValue], since before: TitleEdit) -> [String: JSONValue] {
        var item = current
        func change<Value: Equatable>(_ field: String, _ value: (TitleEdit) -> Value, to json: (Value) -> JSONValue) {
            if value(self) != value(before) { item[field] = json(value(self)) }
        }
        change("Name", { $0.name.trimmed }, to: JSONValue.string)
        change("ForcedSortName", { $0.sortName.trimmed }, to: JSONValue.string)
        change("OriginalTitle", { $0.originalTitle.trimmed }, to: JSONValue.string)
        // Only the first is shown: any others stay.
        change("Taglines", { $0.tagline.trimmed }, to: { line in
            .strings((line.isEmpty ? [] : [line]) + (current["Taglines"]?.strings ?? []).dropFirst())
        })
        change("Overview", { $0.overview.trimmed }, to: JSONValue.string)
        change("ProductionYear", { Int($0.year.trimmed) }, to: { $0.map(JSONValue.integer) ?? .null })
        change("PremiereDate", { $0.premiereDate }, to: { $0.isEmpty ? .null : .string("\($0)T00:00:00.0000000Z") })
        change("CommunityRating", { $0.rating }, to: { $0.map(JSONValue.number) ?? .null })
        change("OfficialRating", { $0.officialRating.trimmed }, to: JSONValue.string)
        change("Genres", { $0.genres }, to: JSONValue.strings)
        change("Tags", { $0.tags }, to: JSONValue.strings)
        change("Studios", { $0.studios }, to: { names in
            let known = current["Studios"]?.values ?? []
            return .array(names.map { name in known.first { $0.fields["Name"]?.text == name } ?? .object(["Name": .string(name)]) })
        })
        change("People", { $0.people }, to: { .array($0.map(\.json)) })
        change("LockData", { $0.isLocked }, to: JSONValue.bool)
        applyProviderIDs(to: &item, since: before)
        applyLocks(to: &item, since: before)
        // The server can't do without these.
        for (field, empty) in [("Genres", JSONValue.array([])), ("Tags", .array([])), ("ProviderIds", .object([:]))]
        where (item[field] ?? .null) == .null {
            item[field] = empty
        }
        for field in Self.notDetails { item[field] = nil }
        // The server leaves these alone when they aren't sent, and its answer
        // may lack some of them: people hidden from this account, or whose
        // entry is gone. Sent back, the list would take those off the title.
        if people == before.people { item["People"] = nil }
        if studios == before.studios { item["Studios"] = nil }
        if tagline.trimmed == before.tagline.trimmed { item["Taglines"] = nil }
        return item
    }

    /// Each by itself: one that was added on the server meanwhile stays.
    private func applyProviderIDs(to item: inout [String: JSONValue], since before: TitleEdit) {
        var ids = item["ProviderIds"]?.fields ?? [:]
        for provider in Set(providerIDs.keys).union(before.providerIDs.keys) {
            let id = (providerIDs[provider] ?? "").trimmed
            guard id != (before.providerIDs[provider] ?? "").trimmed else { continue }
            ids[provider] = id.isEmpty ? nil : .string(id)
        }
        if ids != item["ProviderIds"]?.fields ?? [:] { item["ProviderIds"] = .object(ids) }
    }

    private func applyLocks(to item: inout [String: JSONValue], since before: TitleEdit) {
        let now = item["LockedFields"]?.strings ?? []
        let kept = now.filter { lockedFields.contains($0) || !before.lockedFields.contains($0) }
        let added = lockedFields.filter { !before.lockedFields.contains($0) && !now.contains($0) }
        if kept + added != now { item["LockedFields"] = .strings(kept + added) }
    }
}

private extension EditedPerson {
    var json: JSONValue {
        var fields = asSent
        for (field, value) in [("Name", name), ("Role", role), ("Type", type)] where value != asSent[field]?.text ?? "" {
            fields[field] = .string(value)
        }
        return .object(fields)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
