import SwiftUI

/// Add to Channel on iPhone and iPad: every channel with a checkmark where the
/// title already airs. Tapping an Added channel removes the title; tapping an
/// unchecked one adds it; a rule's checkmark is dimmed and inert. Scheduled
/// channels push a pick of their dayparts. "New Channel…" sits at the bottom.
struct MobileAddToChannelSheet: View {
    let target: ChannelTarget

    @StateObject private var model = ChannelManagementViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemoval: ChannelMenuOption?

    var body: some View {
        NavigationStack {
            List {
                if model.channels.isEmpty && (model.isLoading || model.loadFailed) {
                    MobileChannelLoadState(isLoading: model.isLoading, message: model.errorMessage) {
                        Task { await model.loadMenu(itemId: target.itemId) }
                    }
                } else {
                    Section {
                        ForEach(model.menuEntries) { entry in
                            if let option = entry.single {
                                optionRow(option, logoKey: entry.channel.logo, showsLogo: true)
                            } else {
                                NavigationLink {
                                    daypartList(channelId: entry.id)
                                } label: {
                                    MobileChannelLabel(
                                        logoKey: entry.channel.logo,
                                        title: entry.channel.name,
                                        detail: entry.scheduledSummary,
                                        spokenDetail: entry.spokenSummary
                                    )
                                }
                            }
                        }
                    } header: {
                        Text(target.title)
                    }

                    Section {
                        NavigationLink {
                            MobileNewChannelForm(model: model, seed: target) { created in
                                if created != nil { dismiss() }
                            }
                        } label: {
                            Label("New Channel…", systemImage: "plus")
                                .foregroundStyle(MobileColors.accentText)
                        }
                    }
                }
            }
            .disabled(model.isWorking)
            .channelScreenStyle()
            .navigationTitle("Add to Channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await model.loadMenu(itemId: target.itemId) }
        .channelRemovalConfirmation($pendingRemoval, itemTitle: target.title, model: model) { option in
            Task { await model.apply(option, itemId: target.itemId) }
        }
        .channelErrorAlert(model)
        .preferredColorScheme(.dark)
        .readingTextSize()
    }

    private func daypartList(channelId: String) -> some View {
        let entry = model.menuEntries.first { $0.id == channelId }
        return List {
            Section {
                ForEach(entry?.dayparts ?? []) { option in
                    let daypart = entry?.channel.dayparts.first { $0.index == option.daypartIndex }
                    optionRow(option, logoKey: nil, showsLogo: false, detail: daypart.map(\.scheduleLine))
                }
            } footer: {
                Text("Which part of the day should \(target.title) air in?")
            }
        }
        .disabled(model.isWorking)
        .channelScreenStyle()
        .navigationTitle(entry?.channel.name ?? String(localized: "Channel"))
    }

    private func optionRow(_ option: ChannelMenuOption, logoKey: String?, showsLogo: Bool, detail: String? = nil) -> some View {
        Button {
            if model.removalTakesOffAir(option, itemId: target.itemId) {
                pendingRemoval = option
            } else {
                Task { await model.apply(option, itemId: target.itemId) }
            }
        } label: {
            ReadingRow {
                MobileChannelLabel(logoKey: logoKey, title: option.title, detail: detail, showsLogo: showsLogo)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let via = option.viaLabel {
                    Text(via)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                }
                if option.isChecked {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(option.isEnabled ? MobileColors.accent : Color.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!option.isEnabled)
        .accessibilityLabel(SpokenText.joined([option.title, detail.map(SpokenText.withoutDots) ?? "", option.viaLabel ?? ""]))
        .accessibilityAddTraits(option.isChecked ? .isSelected : [])
    }
}

/// Logo, name and a detail line — the label every management row shares.
struct MobileChannelLabel: View {
    let logoKey: String?
    let title: String
    var detail: String?
    /// `detail` for VoiceOver, where its symbols mean something.
    var spokenDetail: String?
    var showsLogo = true

    var body: some View {
        HStack(spacing: 12) {
            if showsLogo {
                ChannelLogoKeyView(key: logoKey, name: title, size: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Color.primary)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SpokenText.joined([title, spokenDetail ?? detail.map(SpokenText.withoutDots) ?? ""]))
    }
}

struct MobileChannelLoadState: View {
    let isLoading: Bool
    let message: String?
    let retry: () -> Void

    var body: some View {
        if isLoading {
            HStack {
                Spacer()
                LoadingWheel()
                Spacer()
            }
            .listRowBackground(Color.clear)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(message ?? String(localized: "Couldn't load channels."))
                    .foregroundStyle(Color.secondary)
                Button("Try Again", action: retry)
            }
            .announces(message ?? String(localized: "Couldn't load channels."))
        }
    }
}

extension View {
    /// The app is dark throughout; a system list in a sheet otherwise follows
    /// the device's appearance and renders white over the dark UI.
    func channelScreenStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(MobileColors.background)
            .environment(\.colorScheme, .dark)
    }

    /// Ask before removing the last title from a channel nothing else feeds.
    func channelRemovalConfirmation(
        _ pending: Binding<ChannelMenuOption?>,
        itemTitle: String,
        model: ChannelManagementViewModel,
        perform: @escaping (ChannelMenuOption) -> Void
    ) -> some View {
        let channelName = pending.wrappedValue.flatMap { model.channel(id: $0.channelId)?.name }
        return confirmationDialog(
            NamedSentence.takeOffAir(channel: channelName),
            isPresented: Binding(get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: pending.wrappedValue
        ) { option in
            Button("Remove", role: .destructive) { perform(option) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(NamedSentence.lastTitle(itemTitle, channel: channelName))
        }
    }

    /// A failed change, in the server's words where it gave any.
    func channelErrorAlert(_ model: ChannelManagementViewModel) -> some View {
        alert(
            "Couldn't update the channel",
            isPresented: Binding(
                get: { model.errorMessage != nil && !model.loadFailed },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
