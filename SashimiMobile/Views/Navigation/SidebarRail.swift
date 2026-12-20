import SwiftUI

/// Sizes shared by the rail and the content beside it. Kept outside the
/// generic `SidebarRail` because generic types can't hold static stored
/// properties. They are the tvOS rail's (`MainTabView.sidebar`) scaled from a
/// 1920pt ten-foot screen down to an iPad held in the hand.
enum SidebarRailMetrics {
    /// The always-visible rail. The content is laid out beside this width and
    /// never moves when the rail expands.
    static let collapsedWidth: CGFloat = 76
    /// The expanded rail, drawn over the (dimmed) content.
    static let expandedWidth: CGFloat = 280
    /// Width of every icon column, so the icons, the logo and the avatar share
    /// one vertical axis.
    static let iconWidth: CGFloat = 32
    /// Minimum height of the Search section's header strip (its field).
    static let barContentHeight: CGFloat = 40
    /// Size of the account avatar at the foot of the rail.
    static let avatarSize: CGFloat = 40

    /// Side insets of the rail's contents. Collapsed, they centre a 60pt
    /// column; expanded, they match the tvOS panel's lopsided inset.
    static let collapsedInset: CGFloat = 8
    static let expandedLeadingInset: CGFloat = 16
    static let expandedTrailingInset: CGFloat = 12
    /// Extra inset of each row's icon when expanded. Chosen so the icon column
    /// lines up under the centre of the 48pt expanded logo.
    static let expandedRowInset: CGFloat = 8

    /// A row's vertical padding: 11pt, less when the rail is too short to
    /// show every row (iPad landscape with many libraries), down to 4pt, so
    /// the last rows aren't pushed under the account avatar. Past that the
    /// list scrolls. A row is its ~28pt icon, the padding twice, and the 4pt
    /// gap to the next one.
    static func rowVerticalPadding(rows: Int, height: CGFloat) -> CGFloat {
        guard rows > 0, height > 0 else { return 11 }
        let fitting = (height / CGFloat(rows) - 4 - 28) / 2
        return min(11, max(4, fitting.rounded(.down)))
    }

    static let logoCollapsed: CGFloat = 40
    static let logoExpanded: CGFloat = 48

    /// Jellyfin purple, sampled from the logo — the selected row's tint, as on
    /// the tvOS rail.
    @MainActor static var selectedTint: Color { ServerAccent.logoColor(for: ServerAccent.activeKind) }
    /// The tvOS rail's expand/collapse animation.
    static let animation = Animation.easeInOut(duration: 0.28)
}

/// What the rail's Downloads row shows about downloads in flight: the progress
/// ring (with the active + queued count) in place of its icon while anything
/// downloads, the speed beside the label when expanded, and a failed badge.
struct RailDownloadActivity: Equatable {
    var snapshot: DownloadActivitySnapshot = .idle
    var speed: String = ""
    var failedCount: Int = 0

    /// VoiceOver value for the Downloads row; nil when idle.
    var accessibilityValue: String? {
        var parts: [String] = []
        if snapshot.isActive {
            parts.append(String(localized: "\(snapshot.activeCount) in progress"))
        }
        if failedCount > 0 {
            parts.append(String(localized: "\(failedCount) failed"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The iPad's navigation rail, drawn to match the Apple TV's: the sushi mark
/// at the top, the destinations centred between it and the account avatar, the
/// version underneath. It is a slim icon strip that is always on screen and
/// expands over the content to icon + label when the mark is tapped.
/// Selection and collapse policy belong to the caller (`onSelect`), which owns
/// the navigation state.
struct SidebarRail<Footer: View>: View {
    /// The destinations, top to bottom (`SidebarSelection.railItems`). The
    /// caller computes them once, so the rail and the menu bar's ⌘1…⌘9
    /// always agree (the rail used to rebuild them without the Watchlist,
    /// Requests and Dashboard).
    let items: [SidebarSelection]
    let selection: SidebarSelection
    /// Shown on the Downloads row (the iPad has no header indicator).
    var downloadActivity = RailDownloadActivity()
    /// No server: sections that need it are dimmed and can't be selected.
    var isOffline = false
    @Binding var isExpanded: Bool
    let onSelect: (SidebarSelection) -> Void
    /// Drawn at the foot of the rail, above the version (the account / server
    /// menu). It is told whether the rail is expanded so it can add a label.
    @ViewBuilder let footer: (_ isExpanded: Bool) -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            logoButton

            // Centred between the logo and the avatar when it fits, as on tvOS.
            // A long library list scrolls instead: unlike the TV, a touch rail
            // has no focus to drag through the rows as it scrolls.
            GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        let padding = SidebarRailMetrics.rowVerticalPadding(rows: items.count, height: proxy.size.height)
                        ForEach(items, id: \.self) { item in
                            row(item, verticalPadding: padding)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.vertical, 16)

            footer(isExpanded)
                .frame(maxWidth: .infinity, alignment: isExpanded ? .leading : .center)

            versionLabel
        }
        .padding(.top, 12)
        .padding(.bottom, 16)
        .padding(
            .leading,
            isExpanded ? SidebarRailMetrics.expandedLeadingInset : SidebarRailMetrics.collapsedInset
        )
        .padding(
            .trailing,
            isExpanded ? SidebarRailMetrics.expandedTrailingInset : SidebarRailMetrics.collapsedInset
        )
        .frame(
            width: isExpanded ? SidebarRailMetrics.expandedWidth : SidebarRailMetrics.collapsedWidth,
            alignment: .leading
        )
        .frame(maxHeight: .infinity, alignment: .top)
        // Labels fade in while the width is still animating; keep them inside
        // the rail rather than painting over the content.
        .clipped()
        // Dim the contents while the rail rests, full when it is open. Applied
        // before .background so only the foreground fades, not the rail.
        .opacity(isExpanded ? 1 : 0.68)
        .background {
            LinearGradient(
                colors: [MobileColors.background, Color.black],
                startPoint: .top, endPoint: .bottom
            )
            .overlay(
                LinearGradient(
                    colors: [Color.black.opacity(isExpanded ? 0.35 : 0), Color.clear],
                    startPoint: .leading, endPoint: .trailing
                )
            )
            .ignoresSafeArea()
        }
        // Hairline right edge so the rail reads as a defined strip.
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .animation(SidebarRailMetrics.animation, value: isExpanded)
    }

    /// The sushi mark, with the "Sashimi" wordmark beside it when expanded.
    /// It is the rail's open/close control.
    private var logoButton: some View {
        Button {
            withAnimation(SidebarRailMetrics.animation) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                let logoSize = isExpanded ? SidebarRailMetrics.logoExpanded : SidebarRailMetrics.logoCollapsed
                Image("SidebarLogoMark")
                    .resizable().scaledToFit()
                    .frame(width: logoSize, height: logoSize)
                if isExpanded {
                    Text("Sashimi")
                        .font(.system(size: 24, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: isExpanded ? .leading : .center)
            .frame(height: SidebarRailMetrics.logoExpanded)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? LocalizedStringKey("Close menu") : LocalizedStringKey("Open menu"))
        .help(isExpanded ? LocalizedStringKey("Close menu") : LocalizedStringKey("Open menu"))
    }

    private func row(_ item: SidebarSelection, verticalPadding: CGFloat) -> some View {
        let isSelected = selection == item
        let isAvailable = !isOffline || item.isAvailableOffline
        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: 14) {
                rowIcon(item)
                    .frame(width: SidebarRailMetrics.iconWidth)
                if isExpanded {
                    Text(item.displayName)
                        .font(MobileTypography.scaled(17, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .transition(.opacity)
                    if item == .downloads, downloadActivity.snapshot.isActive, !downloadActivity.speed.isEmpty {
                        Text(downloadActivity.speed)
                            .font(MobileTypography.scaled(12))
                            .monospacedDigit()
                            .foregroundStyle(MobileColors.accent.opacity(0.8))
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, isExpanded ? SidebarRailMetrics.expandedRowInset : 0)
            .frame(maxWidth: .infinity, alignment: isExpanded ? .leading : .center)
        }
        .buttonStyle(RailButtonStyle(isSelected: isSelected))
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1 : 0.35)
        // Collapsed rows are icon-only; name them for VoiceOver either way.
        .accessibilityLabel(item.displayName)
        // Hover tooltip on the Mac / iPad pointer: the collapsed rail has no labels (#743).
        .help(item.helpLabel)
        .accessibilityValue(item == .downloads ? downloadActivity.accessibilityValue ?? "" : "")
        .accessibilityHint(isAvailable ? LocalizedStringKey("") : LocalizedStringKey("Unavailable offline"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // Right-click (Mac) / long-press (iPad): drop a library or SashimiTV
        // from the menu (#753). Home and Settings stay.
        .contextMenu {
            if let destination = item.railDestination {
                Button {
                    SideMenuSettings.shared.setShown(false, for: destination)
                } label: {
                    Label("Hide from Side Menu", systemImage: "eye.slash")
                }
            }
        }
    }

    /// The row's symbol. Downloads swaps it for the activity ring while
    /// anything downloads and badges it with the failed count.
    @ViewBuilder
    private func rowIcon(_ item: SidebarSelection) -> some View {
        if item == .downloads {
            Group {
                if downloadActivity.snapshot.isActive {
                    DownloadActivityRing(snapshot: downloadActivity.snapshot, diameter: 28, lineWidth: 3)
                } else {
                    Image(systemName: item.icon)
                        .font(MobileTypography.scaled(22, weight: .semibold))
                }
            }
            .overlay(alignment: .topTrailing) {
                if downloadActivity.failedCount > 0 {
                    Text("\(downloadActivity.failedCount)")
                        .font(MobileTypography.scaled(11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(MobileColors.error, in: Capsule())
                        .offset(x: 8, y: -6)
                }
            }
        } else {
            Image(systemName: item.icon)
                .font(MobileTypography.scaled(22, weight: .semibold))
        }
    }

    /// "v1.6.18", as the tvOS rail shows it: under the avatar in both states.
    private var versionLabel: some View {
        Text("v" + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""))
            .font(MobileTypography.scaled(12, weight: .medium))
            .foregroundStyle(.white.opacity(0.4))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, alignment: isExpanded ? .leading : .center)
            .padding(.top, 6)
            .padding(.leading, isExpanded ? SidebarRailMetrics.expandedRowInset : 0)
    }
}

extension SidebarSelection {
    /// The rail's destinations, top to bottom: Home, then the one list
    /// Settings › Home & Side Menu orders (#841, A1 parity: Search, the
    /// Watchlist, SashimiTV, the libraries, Lists, Requests, Dashboard and
    /// Downloads by default), then Settings. Only Home and Settings never
    /// move. The menu bar's ⌘1…⌘9 number them in this order.
    /// `hidden`: what the user took out of the side menu (#753); `available`:
    /// the Watchlist, Requests, Dashboard and Downloads while they apply (#845).
    static func railItems(
        rowConfigs: [HomeRowConfig],
        libraries: [JellyfinLibrary],
        hidden: Set<RailOrder.Destination> = [],
        savedOrder: [String]? = nil,
        available: [RailOrder.Destination] = [],
        capabilities: ServerCapabilities = .jellyfin
    ) -> [SidebarSelection] {
        var items: [SidebarSelection] = [.home]
        for destination in RailOrder.destinations(
            rowConfigs: rowConfigs,
            libraryIds: libraries.map(\.id),
            hidden: hidden,
            savedOrder: savedOrder,
            available: available
        ) where RailOrder.isOffered(destination, capabilities: capabilities) {
            switch destination {
            case .finTV:
                items.append(.finTV)
            case .library(let id):
                guard let library = libraries.first(where: { $0.id == id }) else { continue }
                items.append(.library(
                    id: library.id,
                    name: library.name,
                    collectionType: library.collectionType
                ))
            case .lists:
                items.append(.lists)
            case .requests:
                items.append(.requests)
            case .dashboard:
                items.append(.dashboard)
            case .watchlist:
                items.append(.watchlist)
            case .search:
                items.append(.search)
            case .downloads:
                items.append(.downloads)
            }
        }
        items.append(.settings)
        return items
    }
}

/// The tvOS rail's row tint, with a press standing in for focus: pressed is
/// white on the soft highlight tvOS draws under the focused row, selected is
/// Jellyfin purple, anything else is dimmed white. No selection band. On the
/// Mac the pointer hovering a row draws the same highlight, as focus does.
private struct RailButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        RailButtonBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct RailButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @State private var isHovered = false

    private var isHighlighted: Bool {
        configuration.isPressed || isHovered
    }

    var body: some View {
        configuration.label
            .foregroundStyle(tint)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.14 : (isHovered ? 0.08 : 0)))
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                if MacPlatform.isMac { isHovered = hovering }
            }
    }

    private var tint: Color {
        if isHighlighted { return .white }
        if isSelected { return SidebarRailMetrics.selectedTint }
        return .white.opacity(0.55)
    }
}

/// Above the account avatar when the libraries didn't load (the server
/// unreachable, the network up): the rail then has none, so it offers to ask
/// again rather than showing nothing.
struct RailRetryLibrariesButton: View {
    let showsLabel: Bool
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.clockwise")
                    .font(MobileTypography.scaled(20))
                    .frame(width: SidebarRailMetrics.iconWidth)
                if showsLabel {
                    Text("Couldn't load libraries. Retry")
                        .font(MobileTypography.scaled(15))
                        .lineLimit(2)
                }
            }
            .foregroundStyle(MobileColors.warning)
            .padding(.horizontal, showsLabel ? SidebarRailMetrics.expandedRowInset : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Couldn't load libraries")
        .accessibilityHint("Tries again")
        .help(String(localized: "Couldn't load libraries. Retry"))
    }
}
