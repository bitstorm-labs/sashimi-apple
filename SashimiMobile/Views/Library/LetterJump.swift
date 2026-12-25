import SwiftUI

/// Going to a letter beside the library, after loading the rest of the library
/// when the letter's titles are further down than what is loaded.
@MainActor
final class LetterJump: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        /// The letter it didn't get to.
        case failed(String)
    }

    @Published private(set) var state = State.idle
    /// The jump to the letter touched last: an earlier one gives way.
    private(set) var task: Task<Void, Never>?

    /// `isCurrent`: whether the page still shows `query`'s list.
    func go(
        to letter: String, in grid: LibraryGridLoader, query: LibraryGridLoader.Query,
        isCurrent: @escaping (LibraryGridLoader.Query) -> Bool, scroll: @escaping (String) -> Void
    ) {
        task?.cancel()
        let order = SortOrder(rawValue: query.sortOrder) ?? .ascending
        let target = { LibraryLetters.target(for: letter, in: grid, order: order) }
        if let target = target() {
            state = .idle
            scroll(target.id)
            return
        }
        state = .loading
        task = Task {
            // Its own task: another letter must not stop the load.
            await Task { await grid.loadAllRemainingItems(query) }.value
            guard !Task.isCancelled else { return }
            state = .idle
            guard isCurrent(query) else { return }
            if let target = target() {
                scroll(target.id)
            } else if grid.loadMoreFailed {
                state = .failed(letter)
            }
        }
    }
}

/// What a jump that has to load shows over the grid: the spinner and the
/// notice under the last loaded title are out of sight from there.
struct LetterJumpNotice: View {
    let state: LetterJump.State
    /// Off again once the grid has loaded more some other way.
    let isFailed: Bool
    let onRetry: (String) -> Void

    var body: some View {
        switch state {
        case .loading:
            pill {
                ProgressView()
                Text("Jumping…")
            }
        case .failed(let letter) where isFailed:
            pill {
                Label("Couldn't load every item.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(MobileColors.warning)
                Button("Retry") { onRetry(letter) }.fontWeight(.semibold)
            }
        case .idle, .failed:
            EmptyView()
        }
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: MobileSpacing.sm, content: content)
            .font(MobileTypography.caption)
            .padding(.horizontal, MobileSpacing.md)
            .padding(.vertical, MobileSpacing.sm)
            .background(.regularMaterial, in: Capsule())
            .padding(MobileSpacing.md)
    }
}
