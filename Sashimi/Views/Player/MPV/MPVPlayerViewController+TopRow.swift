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
        topRow.onFocusTab = { [weak self] tab in self?.focusMoved(to: tab) }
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

    /// A tab was picked: its menu opens below it. A tab with nothing to list
    /// (Info, until it has content) opens nothing; Episodes loads its season
    /// first when it has none yet.
    func openTab(_ tab: MPVMenuTab) {
        guard case .topRow = controls.level else { return }
        if tab == .episodes, needsSeasonEpisodes {
            Task { [weak self] in
                await self?.viewModel.loadSeasonEpisodes()
                guard let self, case .topRow = self.controls.level, !self.needsSeasonEpisodes else { return }
                self.openTab(tab)
            }
            return
        }
        if MPVMenuContent.rows(for: tab, viewModel: viewModel, viewModes: viewModes).isEmpty {
            controls.closeMenu()
        } else {
            controls.openMenu(tab)
        }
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

    /// With a menu open, moving focus up onto another tab shows that tab's
    /// menu, so the open menu always belongs to the tab with focus.
    private func focusMoved(to tab: MPVMenuTab) {
        guard case .topRow(open: let open?) = controls.level, open != tab else { return }
        openTab(tab)
    }

    var needsSeasonEpisodes: Bool {
        guard let id = viewModel.currentItem?.id else { return false }
        return !viewModel.seasonEpisodes.contains { $0.id == id }
    }

    /// Who may take focus follows the state: the row's hosting view only on
    /// the top row; the bar everywhere but under an open menu (so down from
    /// a tab goes into its menu, never past it). Crossing between the bar
    /// and the row moves focus there now.
    func syncFocus() {
        var inRow = false
        var menuOpen = false
        if case .topRow(let open) = controls.level {
            inRow = true
            menuOpen = open != nil
        }
        topRowHost?.view.isUserInteractionEnabled = inRow
        barAnchor.focusAllowed = !menuOpen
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
        set(\.status, open.flatMap { MPVMenuContent.status(for: $0, viewModel: viewModel, viewModes: viewModes) })
        // Last, so the panel's focus hand-off sees its rows.
        set(\.openTab, open)
    }

    private func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<MPVTopRowModel, Value>, _ value: Value) {
        if topRow[keyPath: keyPath] != value { topRow[keyPath: keyPath] = value }
    }
}
