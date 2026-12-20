import SwiftUI

/// The Lists destination on iPhone (from Libraries) and iPad/Mac (the side
/// menu): your lists, then everyone's public lists.
struct MobileListsView: View {
    @StateObject private var model = ListsPageViewModel()
    @ObservedObject private var store = SharedListsStore.shared
    @ObservedObject private var watchlist = WatchlistStore.shared
    @State private var creating = false

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 260), spacing: MobileSpacing.md, alignment: .top)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MobileSpacing.xl) {
                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    section(String(localized: "Your lists")) {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: MobileSpacing.md) {
                            if let card = watchlist.card {
                                NavigationLink {
                                    MobileWatchlistView()
                                } label: {
                                    MobileWatchlistCard(card: card)
                                }
                                .buttonStyle(.plain)
                            }
                            ForEach(model.mine) { card in
                                cardLink(card, isOwn: true)
                            }
                            Button { creating = true } label: {
                                // A definite frame with the label laid over it,
                                // the same size as a list's cover.
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(MobileColors.textTertiary, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                                    .aspectRatio(PosterStack.aspectRatio, contentMode: .fit)
                                    .overlay {
                                        Label("New List", systemImage: "plus")
                                            .font(MobileTypography.title)
                                            .foregroundStyle(MobileColors.textSecondary)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    section(String(localized: "From others")) {
                        if model.others.isEmpty {
                            Text(model.failed ? LocalizedStringKey("Couldn't load lists.") : LocalizedStringKey("No one has shared a list yet."))
                                .font(MobileTypography.body)
                                .foregroundStyle(MobileColors.textTertiary)
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: MobileSpacing.md) {
                                ForEach(model.others) { card in
                                    cardLink(card, isOwn: false)
                                }
                            }
                        }
                    }
                }
            }
            .padding(MobileSpacing.md)
        }
        .background(MobileColors.background)
        .navigationTitle("Lists")
        .refreshable {
            async let watchlistLoad: Void = watchlist.refresh()
            await model.load()
            await watchlistLoad
        }
        .task { await model.load() }
        .task { await watchlist.refresh() }
        .sheet(isPresented: $creating) {
            MobileNewListSheet(title: String(localized: "New List"), confirmTitle: String(localized: "Create")) { name, isPublic in
                await model.create(name: name, isPublic: isPublic) != nil
            }
            .dismissesOnOutsideTap()
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: MobileSpacing.sm) {
            Text(title)
                .font(MobileTypography.headline)
                .foregroundStyle(MobileColors.textPrimary)
            content()
        }
    }

    private func cardLink(_ card: ListCard, isOwn: Bool) -> some View {
        NavigationLink {
            MobileListDetailView(list: card.list)
        } label: {
            MobileListCard(card: card, isOwn: isOwn, isSubscribed: store.isSubscribed(card.id))
        }
        .buttonStyle(.plain)
    }
}

struct MobileListCard: View {
    let card: ListCard
    let isOwn: Bool
    let isSubscribed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MobileSpacing.xxs) {
            MobilePosterStackCover(posters: card.coverPosters, placeholder: "list.bullet.rectangle")
                .overlay(alignment: .topTrailing) {
                    if isSubscribed {
                        Label("Subscribed", systemImage: "checkmark")
                            .font(MobileTypography.scaled(11, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.75), in: Capsule())
                            .padding(6)
                    }
                }
            Text(card.list.name)
                .font(MobileTypography.title)
                .foregroundStyle(MobileColors.textPrimary)
                .lineLimit(1)
            Text(card.subtitle(isOwn: isOwn))
                .font(MobileTypography.caption)
                .foregroundStyle(MobileColors.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Name and Public switch for a new list.
struct MobileNewListSheet: View {
    let title: String
    let confirmTitle: String
    /// Whether the list was made. The sheet closes only then: on a failure
    /// the typed name stays, with the error under it, to try again.
    let onCreate: (String, Bool) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isPublic = false
    @State private var isCreating = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                } footer: {
                    if failed {
                        Text("Couldn't create the list")
                            .foregroundStyle(MobileColors.warning)
                    }
                }
                Section {
                    Toggle("Public", isOn: $isPublic)
                } footer: {
                    Text(isPublic ? ListText.publicFootnote : "Only you can see it.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle) { create() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || isCreating)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func create() {
        isCreating = true
        failed = false
        Task {
            let created = await onCreate(name, isPublic)
            isCreating = false
            if created { dismiss() } else { failed = true }
        }
    }
}
