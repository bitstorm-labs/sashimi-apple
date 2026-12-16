import SwiftUI
import UIKit

/// The top row (mockup 1) and its menus (mockup 3) on the mpv screen:
/// opening and picking, and keeping who may take focus in step with
/// `MPVControlsState`.
extension MPVPlayerViewController {
    /// Above the bar. Its hosting view takes focus only while the state is
    /// on the top row (`syncFocus`), so the focus engine can never wander
    /// into it from the bar, nor stay there once the state has left.
    func installTopRow() {
        topRow.onOpen = { [weak self] tab in self?.openTab(tab) }
        topRow.onChoose = { [weak self] row in Task { await self?.choose(row) } }
        // Only arriving on a tab re-syncs: focus leaving one is either into
        // a menu (the open menu already keeps the bar out) or the swipe down
        // to the bar itself, which must not lose the bar mid-move.
        topRow.onTabFocus = { [weak self] onTab in
            guard let self, self.focusIsOnTab != onTab else { return }
            self.focusIsOnTab = onTab
            if onTab { self.syncFocus() }
        }
        let host = UIHostingController(rootView: MPVTopRow(model: topRow))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        topRowHost = host
    }

    // MARK: Top row

    /// Select on a tab: `MPVControlsState.selectTab` decides (open it,
    /// close it if open, nothing for a tab with nothing to show). Episodes
    /// loads its season first when it has none yet.
    func openTab(_ tab: MPVMenuTab) {
        guard case .topRow = controls.level else { return }
        if tab == .episodes, needsSeasonEpisodes {
            Task { [weak self] in
                await self?.viewModel.loadSeasonEpisodes()
                // Opens rather than toggles: a second select made while the
                // season loaded must not close what the first one opens.
                guard let self, case .topRow = self.controls.level else { return }
                // A failed or empty load opens nothing; say so rather than
                // leave the select looking ignored.
                guard !self.needsSeasonEpisodes else {
                    return self.viewModel.showPlaybackNotice(String(
                        localized: "Couldn't load episodes",
                        comment: "Player notice: the Episodes menu could not load the season's episodes"
                    ))
                }
                self.controls.openMenu(tab)
                self.afterStateChange()
            }
            return
        }
        controls.selectTab(tab, hasRows: MPVMenuContent.hasContent(tab, viewModel: viewModel, viewModes: viewModes))
        afterStateChange()
    }

    /// A menu row was picked: the menu closes back to its tab, then the pick
    /// runs (a quality or episode change can take seconds).
    func choose(_ row: MPVMenuRow) async {
        guard case .topRow(open: let open?) = controls.level else { return }
        controls.closeMenu()
        afterStateChange()
        await MPVMenuContent.choose(row, in: open, viewModel: viewModel, viewModes: viewModes)
        publish()
    }

    var needsSeasonEpisodes: Bool {
        guard let id = viewModel.currentItem?.id else { return false }
        return !viewModel.seasonEpisodes.contains { $0.id == id }
    }

    /// Who may take focus follows the state: the row's hosting view only on
    /// the top row; the bar as `barTakesFocus` says (so down from a tab
    /// goes into its menu, never past it). Crossing between the bar
    /// and the row moves focus there now.
    func syncFocus() {
        var inRow = false
        var menuOpen = false
        if case .topRow(let open) = controls.level {
            inRow = true
            menuOpen = open != nil
        }
        topRowHost?.view.isUserInteractionEnabled = inRow
        barAnchor.focusAllowed = Self.barTakesFocus(
            level: controls.level, skipPillOwnsFocus: skipPillOwnsFocus, focusIsOnTab: focusIsOnTab
        )
        // The row's own focus engine moves between tabs and rows.
        panRecognizer.isEnabled = !inRow
        guard inRow != rowOwnsFocus else { return }
        rowOwnsFocus = inRow
        if inRow, needsSeasonEpisodes, MPVMenuContent.tabs(viewModel: viewModel).contains(.episodes) {
            Task { [weak self] in await self?.viewModel.loadSeasonEpisodes() }
        }
        guard isViewLoaded else { return }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Whether the bar's anchor may take focus. Never under the Skip pill
    /// or an open menu; on the top row only while focus is on a tab
    /// (`focusIsOnTab`, from the row's own focus state). While a closing
    /// menu's panel is removed focus is still on one of its rows, so UIKit
    /// can't re-home it to the bar (which `didUpdateFocus` reads as down,
    /// skipping a level). Closing with focus already on the tab (Info,
    /// which has no rows, or select on the open tab) moves no focus, and
    /// the bar is open to a swipe down straight away.
    static func barTakesFocus(level: MPVControlsState.Level, skipPillOwnsFocus: Bool, focusIsOnTab: Bool) -> Bool {
        if skipPillOwnsFocus { return false }
        guard case .topRow(let open) = level else { return true }
        return open == nil && focusIsOnTab
    }

    func publishTopRow() {
        var open: MPVMenuTab?
        var active = false
        if case .topRow(let tab) = controls.level {
            active = true
            open = tab
        }
        set(\.isVisible, controls.level == .bar || active)
        set(\.isActive, active)
        set(\.tabs, MPVMenuContent.tabs(viewModel: viewModel))
        set(\.rows, open.map { MPVMenuContent.rows(for: $0, viewModel: viewModel, viewModes: viewModes) } ?? [])
        set(\.info, open == .info ? MPVInfoContent.make(viewModel: viewModel) : nil)
        set(\.status, open.flatMap { MPVMenuContent.status(for: $0, viewModel: viewModel, viewModes: viewModes) })
        // Last, so the panel's focus hand-off sees its rows.
        set(\.openTab, open)
    }

    private func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<MPVTopRowModel, Value>, _ value: Value) {
        if topRow[keyPath: keyPath] != value { topRow[keyPath: keyPath] = value }
    }
}
