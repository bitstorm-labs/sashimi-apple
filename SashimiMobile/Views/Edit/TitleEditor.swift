import SwiftUI

/// Edit Metadata or Edit Artwork, asked for in a title's menu.
struct TitleEditRequest: Identifiable {
    enum Page { case metadata, artwork }

    let id = UUID()
    let page: Page
    let item: BaseItemDto
    let editing: TitleEditing

    /// `serverID` is the title's server (nil: the active one). Nil when it
    /// can't be edited there by whoever is signed in.
    @MainActor
    init?(_ page: Page, of item: BaseItemDto, serverID: String?) {
        guard SessionManager.shared.itemServerActions(for: item, serverID: serverID).edit,
              let editing = TitleEditing(serverID: serverID) else { return nil }
        self.page = page
        self.item = item
        self.editing = editing
    }
}

/// Edit Metadata and Edit Artwork in a title's menu, for administrators.
struct TitleEditMenuItems: View {
    let item: BaseItemDto
    let serverID: String?
    let open: (TitleEditRequest?) -> Void

    var body: some View {
        if SessionManager.shared.itemServerActions(for: item, serverID: serverID).edit {
            Button {
                open(TitleEditRequest(.metadata, of: item, serverID: serverID))
            } label: {
                Label("Edit Metadata", systemImage: "pencil")
            }
            Button {
                open(TitleEditRequest(.artwork, of: item, serverID: serverID))
            } label: {
                Label("Edit Artwork", systemImage: "photo.on.rectangle")
            }
        }
    }
}

extension View {
    func titleEditor(_ request: Binding<TitleEditRequest?>) -> some View {
        sheet(item: request) { TitleEditorSheet(request: $0) }
    }

    func discardQuestion(_ isAsked: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        alert("Discard your changes?", isPresented: isAsked) {
            Button("Discard Changes", role: .destructive, action: discard)
            Button("Keep Editing", role: .cancel) {}
        }
    }

    func editFailureAlert(_ failure: Binding<EditFailure?>) -> some View {
        alert(
            failure.wrappedValue?.title ?? "",
            isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.wrappedValue?.reason ?? "")
        }
    }
}

private struct TitleEditorSheet: View {
    let request: TitleEditRequest
    @ObservedObject private var session = SessionManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch request.page {
            case .metadata: EditMetadataView(item: request.item, editing: request.editing)
            case .artwork: EditArtworkView(item: request.item, editing: request.editing)
            }
        }
        .tint(MobileColors.accent)
        // Somebody else has signed in: what is open here isn't theirs.
        .onChange(of: session.editingIdentity) { _, _ in
            if !request.editing.isStillHere() { dismiss() }
        }
    }
}

/// A page whose contents didn't arrive.
struct EditLoadFailure: View {
    let title: LocalizedStringKey
    let reason: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } description: {
            Text(reason)
        } actions: {
            Button("Try Again", action: retry)
        }
    }
}
