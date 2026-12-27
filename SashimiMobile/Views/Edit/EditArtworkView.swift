import NukeUI
import SwiftUI

/// Edit Artwork: the pictures a title has, and those its server's providers
/// offer in their place.
struct EditArtworkView: View {
    enum Page: Hashable {
        case offers(ArtworkKind)
        case picture(ArtworkKind, OfferedArtwork)
    }

    let item: BaseItemDto
    @StateObject private var model: EditArtworkModel
    @State private var path: [Page] = []
    @State private var toDelete: TitleArtwork?
    @Environment(\.dismiss) private var dismiss

    init(item: BaseItemDto, editing: TitleEditing) {
        self.init(item: item, model: EditArtworkModel(itemID: item.id, editing: editing))
    }

    init(item: BaseItemDto, model: EditArtworkModel) {
        self.item = item
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        NavigationStack(path: $path) {
            pictures
                .channelScreenStyle()
                .navigationTitle("Edit Artwork")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isBusy { ProgressView() } else { Button("Done") { dismiss() } }
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    Group {
                        switch page {
                        case .offers(let kind): ArtworkOffersView(kind: kind, model: model)
                        case .picture(let kind, let offer): OfferedArtworkView(kind: kind, offer: offer, model: model)
                        }
                    }
                    .channelScreenStyle()
                    .navigationBarBackButtonHidden(model.isBusy)
                }
        }
        .interactiveDismissDisabled(model.isBusy)
        .alert(
            "Delete this picture?",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete
        ) { picture in
            Button("Delete", role: .destructive) { model.delete(picture) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It is deleted on your server, for everyone.")
        }
        .editFailureAlert($model.failure)
        // A picture was put in: back to the title's pictures.
        .onChange(of: model.offers == nil) { _, areClosed in if areClosed { path = [] } }
        .onChange(of: path) { _, path in if path.isEmpty { model.closeOffers() } }
        .onChange(of: model.isOver) { _, isOver in if isOver { dismiss() } }
        .task { await model.load() }
    }

    @ViewBuilder private var pictures: some View {
        if let images = model.images {
            Form {
                ForEach(ArtworkKind.kinds(of: item.type), id: \.self) { kind in
                    Section(kind.title) {
                        let own = images.filter { $0.type == kind.type }
                        if !own.isEmpty {
                            WrappingHStack(spacing: 12, lineSpacing: 12) {
                                ForEach(Array(own.enumerated()), id: \.offset) { index, image in
                                    picture(image, kind: kind, number: own.count > 1 ? index + 1 : nil)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        NavigationLink(value: Page.offers(kind)) {
                            Label(kind.isAdded ? LocalizedStringKey("Add a Picture") : LocalizedStringKey("Choose a Picture"), systemImage: "photo.badge.plus")
                        }
                    }
                }
            }
            .disabled(model.isBusy)
        } else {
            Group {
                if let reason = model.loadFailure {
                    EditLoadFailure(title: "Couldn't Load the Pictures", reason: reason) { Task { await model.load() } }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func picture(_ image: TitleArtwork, kind: ArtworkKind, number: Int?) -> some View {
        let height: CGFloat = kind == .poster ? 150 : min(110, 260 / kind.aspect)
        return ArtworkPicture(
            request: model.imageURL(image, maxWidth: ImageSizing.pixelWidth(points: height * kind.aspect))
                .map { SashimiImagePipeline.request(url: $0, serverID: model.serverID) }
        )
        .frame(width: height * kind.aspect, height: height)
        .accessibilityElement()
        .accessibilityLabel(number.map { "\(kind.title), \($0)" } ?? kind.title)
        .accessibilityAddTraits(.isImage)
        // Beside the picture, not on it: its corner is dark or light as it likes.
        .padding(.trailing, 22)
        .overlay(alignment: .topTrailing) {
            Button {
                toDelete = image
            } label: {
                Image(systemName: "trash.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color(white: 0.3))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(number.map { LocalizedStringKey("Delete picture \($0)") } ?? "Delete Picture")
        }
    }
}

/// What the providers have of one kind.
private struct ArtworkOffersView: View {
    let kind: ArtworkKind
    @ObservedObject var model: EditArtworkModel

    private var offers: ArtworkOffers? { model.offers?.kind == kind ? model.offers : nil }
    private var minWidth: CGFloat { kind.aspect < 1 ? 105 : 160 }

    var body: some View {
        ScrollView {
            Toggle("All Languages", isOn: Binding(
                get: { offers?.allLanguages == true }, set: { model.choose(kind, allLanguages: $0) }
            ))
            .padding(.bottom, MobileSpacing.sm)
            if let reason = offers?.failure {
                EditLoadFailure(title: "Couldn't Load the Pictures", reason: reason) {
                    model.choose(kind, allLanguages: offers?.allLanguages == true)
                }
            } else if let found = offers?.found {
                if found.isEmpty {
                    ContentUnavailableView("Nothing Found", systemImage: "photo.on.rectangle.angled")
                } else {
                    grid(found)
                }
            } else {
                ProgressView().padding(.top, 60)
            }
        }
        .contentMargins(MobileSpacing.md, for: .scrollContent)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if offers == nil { model.choose(kind) } }
    }

    private func grid(_ found: [OfferedArtwork]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: 12, alignment: .top)], spacing: 16) {
            ForEach(Array(found.enumerated()), id: \.offset) { _, offer in
                NavigationLink(value: EditArtworkView.Page.picture(kind, offer)) {
                    VStack(alignment: .leading, spacing: 4) {
                        ArtworkPicture(request: offer.thumbnail)
                            .aspectRatio(kind.aspect, contentMode: .fit)
                        Text(offer.details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One of them, large, to put in or not.
private struct OfferedArtworkView: View {
    let kind: ArtworkKind
    let offer: OfferedArtwork
    @ObservedObject var model: EditArtworkModel

    var body: some View {
        ScrollView {
            VStack(spacing: MobileSpacing.md) {
                ArtworkPicture(request: offer.picture)
                    .aspectRatio(offer.aspect ?? kind.aspect, contentMode: .fit)
                    .frame(maxWidth: 500, maxHeight: 480)
                    .accessibilityElement()
                    .accessibilityLabel(kind.title)
                    .accessibilityAddTraits(.isImage)
                Text(offer.details)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if !kind.isAdded, model.images?.contains(where: { $0.type == kind.type }) == true {
                    Text("It takes the place of the one your server has now.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .contentMargins(MobileSpacing.md, for: .scrollContent)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isBusy {
                    ProgressView()
                } else {
                    Button(kind.isAdded ? LocalizedStringKey("Add") : LocalizedStringKey("Use")) { model.use(offer, as: kind) }
                }
            }
        }
    }
}

/// A picture, whole, on a ground that shows its edges.
private struct ArtworkPicture: View {
    let request: ImageRequest?

    var body: some View {
        LazyImage(request: request) { state in
            ZStack {
                Color.white.opacity(0.08)
                if let image = state.image {
                    image.resizable().scaledToFit()
                } else if request == nil || state.error != nil {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private extension OfferedArtwork {
    /// From the provider itself, without a sign-in.
    var thumbnail: ImageRequest? { WebPicture.url(thumbnailUrl ?? url).map(SashimiImagePipeline.request(webPicture:)) }
    var picture: ImageRequest? { WebPicture.url(url).map(SashimiImagePipeline.request(webPicture:)) }

    var aspect: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    /// TheMovieDb · 1000 × 1500 · English
    var details: String {
        var parts = [provider ?? ""]
        if aspect != nil, let width, let height { parts.append("\(width)\u{00A0}×\u{00A0}\(height)") }
        if let language { parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
