import SwiftUI

/// Signing out, or removing servers, from Settings.
@MainActor
enum ServerRemoval: Equatable {
    case signOut
    case remove([String])

    private var serverIDs: Set<String> {
        switch self {
        case .signOut: return Set([SessionManager.shared.activeServerId].compactMap { $0 })
        case .remove(let ids): return Set(ids)
        }
    }

    /// Asked about first only when it takes unfinished downloads along (#1116).
    var question: ServerRemovalQuestion? {
        let count = DownloadManager.shared.unfinishedDownloads(of: serverIDs).count
        return count > 0 ? ServerRemovalQuestion(removal: self, unfinishedDownloads: count) : nil
    }

    func perform() {
        switch self {
        case .signOut: SessionManager.shared.logout()
        case .remove(let ids): Task { for id in ids { await SessionManager.shared.removeServer(id: id) } }
        }
    }

    /// Goes ahead, or puts the question on screen.
    func request(asking shown: Binding<ServerRemovalQuestion?>) {
        if let question { shown.wrappedValue = question } else { perform() }
    }
}

@MainActor
struct ServerRemovalQuestion: Equatable {
    let removal: ServerRemoval
    let unfinishedDownloads: Int

    var title: String {
        switch removal {
        case .signOut: return String(localized: "Sign Out?")
        case .remove: return String(localized: "Remove Server?")
        }
    }

    var confirm: String {
        switch removal {
        case .signOut: return String(localized: "Sign Out")
        case .remove: return String(localized: "Remove Server")
        }
    }

    /// Whole sentences, so translations need no English plural rules.
    var message: String {
        unfinishedDownloads == 1
            ? String(localized: "1 unfinished download will be removed. Finished downloads stay on your device.")
            : String(localized: "\(unfinishedDownloads) unfinished downloads will be removed. Finished downloads stay on your device.")
    }
}

extension View {
    func serverRemovalQuestion(_ shown: Binding<ServerRemovalQuestion?>) -> some View {
        alert(
            shown.wrappedValue?.title ?? "",
            isPresented: Binding(get: { shown.wrappedValue != nil }, set: { if !$0 { shown.wrappedValue = nil } }),
            presenting: shown.wrappedValue
        ) { question in
            Button(question.confirm, role: .destructive) { question.removal.perform() }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(question.message)
        }
    }
}
