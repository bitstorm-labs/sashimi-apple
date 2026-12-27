import SwiftUI

/// Edit Metadata: a title's details in a form, saved all at once.
struct EditMetadataView: View {
    @StateObject private var model: EditMetadataModel
    @State private var asksToDiscard = false
    @State private var editedPerson: PersonDraft?
    @Environment(\.dismiss) private var dismiss

    init(itemID: String, editing: TitleEditing) {
        _model = StateObject(wrappedValue: EditMetadataModel(itemID: itemID, editing: editing))
    }

    /// Tests and previews: a model that has loaded already.
    init(model: EditMetadataModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        NavigationStack {
            content
                // "Edit Metadata" is too long beside the buttons in some languages.
                .navigationTitle("Metadata")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if model.isChanged { asksToDiscard = true } else { dismiss() }
                        }
                        .disabled(model.isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isSaving {
                            ProgressView().accessibilityLabel("Saving…")
                        } else {
                            Button("Save") { model.save() }.disabled(!model.canSave)
                        }
                    }
                }
        }
        .interactiveDismissDisabled(model.isChanged || model.isSaving)
        .alert("Discard your changes?", isPresented: $asksToDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .editFailureAlert($model.saveFailure)
        .onChange(of: model.isDone) { _, isDone in if isDone { dismiss() } }
        .task { await model.load() }
    }

    @ViewBuilder private var content: some View {
        if let edit = Binding($model.edit) {
            form(edit)
                .channelScreenStyle()
                .disabled(model.isSaving)
        } else {
            Group {
                if let reason = model.loadFailure {
                    EditLoadFailure(title: "Couldn't Load the Metadata", reason: reason) { Task { await model.load() } }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .channelScreenStyle()
        }
    }

    private func form(_ edit: Binding<TitleEdit>) -> some View {
        Form {
            Section {
                Toggle("Lock This Title", isOn: edit.isLocked)
            } footer: {
                Text("A metadata refresh leaves a locked title alone. The lock next to a field keeps only that field.")
            }
            Section {
                field("Title", edit.name, lock: .name, problem: edit.wrappedValue.isNameMissing ? "A title is required." : nil)
                field("Sort Title", edit.sortName, prompt: "Made from the title")
                field("Original Title", edit.originalTitle)
                field("Tagline", edit.tagline)
                field("Overview", edit.overview, lock: .overview, isLong: true)
            }
            Section {
                field("Year", edit.year, problem: edit.wrappedValue.isYearWrong ? "Enter four digits." : nil)
                    .keyboardType(.numberPad)
                PremiereDateRow(date: edit.premiereDate, year: edit.wrappedValue.year)
                field("Rating", edit.communityRating, problem: edit.wrappedValue.isRatingWrong ? "Enter a number from 0 to 10." : nil)
                    .keyboardType(.decimalPad)
                field("Parental Rating", edit.officialRating, lock: .officialRating)
                    .autocorrectionDisabled()
            }
            words(.genres, edit, title: "Genres", prompt: "Add a Genre", lock: .genres)
            words(.tags, edit, title: "Tags", prompt: "Add a Tag", lock: .tags)
            words(.studios, edit, title: "Studios", prompt: "Add a Studio", lock: .studios)
            people(edit)
            providerIDs(edit)
        }
        .sheet(item: $editedPerson) { draft in
            EditPersonView(draft: draft) { person in
                if let index = draft.index {
                    if let person { edit.wrappedValue.people[index] = person } else { edit.wrappedValue.people.remove(at: index) }
                } else if let person {
                    edit.wrappedValue.people.append(person)
                }
            }
        }
    }

    // MARK: - Fields

    private func field(
        _ title: LocalizedStringResource, _ text: Binding<String>, prompt: LocalizedStringKey? = nil,
        lock: LockableField? = nil, isLong: Bool = false, problem: LocalizedStringKey? = nil
    ) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(String(localized: title), text: text, prompt: Text(prompt ?? ""), axis: isLong ? .vertical : .horizontal)
                if let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            if let lock { lockButton(lock, title) }
        }
    }

    private func lockButton(_ field: LockableField, _ title: LocalizedStringResource) -> some View {
        let isLocked = model.edit?.isLocked(field) == true
        return Button {
            model.edit?.toggleLock(field)
        } label: {
            Image(systemName: isLocked ? "lock.fill" : "lock.open")
                .font(.body)
                .foregroundStyle(isLocked ? MobileColors.accent : .secondary)
                .frame(minWidth: 44, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Lock: \(String(localized: title))")
        .accessibilityAddTraits(isLocked ? .isSelected : [])
    }

    private func header(_ title: LocalizedStringResource, lock: LockableField) -> some View {
        HStack {
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer()
            lockButton(lock, title)
        }
    }

    private func words(
        _ words: EditMetadataModel.Words, _ edit: Binding<TitleEdit>,
        title: LocalizedStringResource, prompt: LocalizedStringKey, lock: LockableField
    ) -> some View {
        Section {
            if !edit.wrappedValue[words].isEmpty {
                WrappingHStack(spacing: 8, lineSpacing: 8) {
                    ForEach(Array(edit.wrappedValue[words].enumerated()), id: \.offset) { index, word in
                        Button {
                            edit.wrappedValue[words].remove(at: index)
                        } label: {
                            HStack(spacing: 6) {
                                Text(word)
                                Image(systemName: "xmark").font(.caption2.bold()).foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(word)")
                    }
                }
                .padding(.vertical, 4)
            }
            HStack {
                TextField(prompt, text: Binding(get: { model.typed[words] ?? "" }, set: { model.typed[words] = $0 }))
                    .submitLabel(.done)
                    .onSubmit { model.addTyped(words) }
                if model.typed[words]?.isEmpty == false {
                    Button("Add") { model.addTyped(words) }.buttonStyle(.borderless)
                }
            }
        } header: {
            header(title, lock: lock)
        }
    }

    private func people(_ edit: Binding<TitleEdit>) -> some View {
        Section {
            ForEach(Array(edit.wrappedValue.people.enumerated()), id: \.offset) { index, person in
                Button {
                    editedPerson = PersonDraft(index: index, person: person)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.name)
                        Text([PersonKind.title(person.type), person.role].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { edit.wrappedValue.people.remove(atOffsets: $0) }
            .onMove { edit.wrappedValue.people.move(fromOffsets: $0, toOffset: $1) }
            Button("Add Person") {
                editedPerson = PersonDraft(index: nil, person: EditedPerson(name: "", role: "", type: PersonKind.actor.rawValue))
            }
        } header: {
            header("Cast & Crew", lock: .cast)
        }
    }

    private func providerIDs(_ edit: Binding<TitleEdit>) -> some View {
        let known = ["Tmdb": "TMDB", "Imdb": "IMDb", "Tvdb": "TheTVDB"]
        let others = Set(model.before?.providerIDs.keys.map { $0 } ?? []).subtracting(known.keys).sorted()
        return Section("Provider IDs") {
            ForEach(["Tmdb", "Imdb", "Tvdb"] + others, id: \.self) { provider in
                LabeledContent {
                    TextField(known[provider] ?? provider, text: Binding(
                        get: { edit.wrappedValue.providerIDs[provider] ?? "" },
                        set: { edit.wrappedValue.providerIDs[provider] = $0 }
                    ), prompt: Text(verbatim: "–"))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                } label: {
                    Text(verbatim: known[provider] ?? provider)
                }
            }
        }
    }
}

// MARK: - Premiere date

/// A day without a time zone, as the server keeps it.
private struct PremiereDateRow: View {
    @Binding var date: String
    /// The year to begin with when there is no date yet.
    let year: String

    var body: some View {
        HStack {
            if let day = EditedDay.date(date) {
                DatePicker(
                    "Premiere Date", selection: Binding(get: { day }, set: { date = EditedDay.text($0) }), displayedComponents: .date
                )
                .environment(\.calendar, EditedDay.calendar)
                .environment(\.timeZone, EditedDay.calendar.timeZone)
                Button {
                    date = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove the premiere date")
            } else {
                Text("Premiere Date")
                Spacer()
                Button("Add") {
                    date = EditedDay.date("\(year.trimmingCharacters(in: .whitespaces))-01-01") == nil
                        ? EditedDay.text(Date()) : "\(year.trimmingCharacters(in: .whitespaces))-01-01"
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Add a premiere date")
            }
        }
    }
}

enum EditedDay {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()

    static func date(_ text: String) -> Date? { text.count == 10 ? formatter.date(from: text) : nil }
    static func text(_ date: Date) -> String { formatter.string(from: date) }
}

// MARK: - A person

/// What a person did, by Jellyfin's names. It has more; one of those stays.
enum PersonKind: String, CaseIterable {
    case actor = "Actor"
    case guestStar = "GuestStar"
    case director = "Director"
    case writer = "Writer"
    case producer = "Producer"
    case composer = "Composer"
    case creator = "Creator"

    static func title(_ type: String) -> String {
        switch PersonKind(rawValue: type) {
        case .actor: return String(localized: "Actor")
        case .guestStar: return String(localized: "Guest Star")
        case .director: return String(localized: "Director")
        case .writer: return String(localized: "Writer")
        case .producer: return String(localized: "Producer")
        case .composer: return String(localized: "Composer")
        case .creator: return String(localized: "Creator")
        case nil: return type
        }
    }
}

struct PersonDraft: Identifiable {
    let id = UUID()
    /// The place in the list; nil for somebody new.
    let index: Int?
    var person: EditedPerson
}

private struct EditPersonView: View {
    @State var draft: PersonDraft
    /// Nil removes the person.
    let finish: (EditedPerson?) -> Void
    @Environment(\.dismiss) private var dismiss

    private var name: String { draft.person.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var kinds: [String] {
        let known = PersonKind.allCases.map(\.rawValue)
        return known.contains(draft.person.type) ? known : [draft.person.type] + known
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.person.name)
                    Picker("Job", selection: $draft.person.type) {
                        ForEach(kinds, id: \.self) { Text(PersonKind.title($0)).tag($0) }
                    }
                    TextField("Role", text: $draft.person.role)
                }
                if draft.index != nil {
                    Button("Remove", role: .destructive) {
                        finish(nil)
                        dismiss()
                    }
                }
            }
            .channelScreenStyle()
            .navigationTitle(draft.index == nil ? LocalizedStringKey("Add Person") : LocalizedStringKey("Edit Person"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        draft.person.name = name
                        finish(draft.person)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
