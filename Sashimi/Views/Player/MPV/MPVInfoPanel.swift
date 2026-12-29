import SwiftUI

/// What the Info tab shows: the title, a year · rating line, the overview,
/// then the stream's details (`PlayerViewModel.streamDetails`) as rows.
struct MPVInfoContent: Equatable {
    struct Row: Equatable, Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    let title: String
    let subtitle: String?
    let meta: String?
    let overview: String?
    let rows: [Row]

    var spoken: String {
        ([title, subtitle, meta, overview].compactMap { $0 } + rows.map { "\($0.label) \($0.value)" }).joined(separator: ", ")
    }

    /// Nil with nothing playing.
    @MainActor static func make(viewModel: PlayerViewModel) -> MPVInfoContent? {
        guard let item = viewModel.currentItem else { return nil }
        let lines = PlayerTransportText.titleLines(for: item)
        let overview = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MPVInfoContent(
            title: lines.title,
            subtitle: lines.subtitle,
            meta: meta(for: item),
            overview: overview?.isEmpty == false ? overview : nil,
            rows: rows(viewModel.streamDetails, delivery: delivery(viewModel))
        )
    }

    /// "2021 · PG-13 · ★ 7.9", leaving out what the item lacks.
    static func meta(for item: BaseItemDto) -> String? {
        var parts: [String] = []
        if item.type == .episode {
            if let date = PlayerInfoText.releaseDate(for: item) { parts.append(date) }
        } else if let year = item.displayYear {
            parts.append(String(year))
        }
        if let rating = item.officialRating, !rating.isEmpty { parts.append(rating) }
        if let score = item.communityRating, score > 0 { parts.append("★ " + String(format: "%.1f", score)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Transcode" / "Direct play"; nil with no stream negotiated.
    @MainActor static func delivery(_ viewModel: PlayerViewModel) -> String? {
        guard viewModel.currentMediaSource != nil else { return nil }
        return viewModel.isServerTranscode
            ? String(localized: "Transcode", comment: "Info panel: the server re-encodes the stream")
            : String(localized: "Direct play")
    }

    static func rows(_ details: StreamDetails, delivery: String?) -> [Row] {
        func format(_ value: String?, _ field: StreamDetails.Field) -> String? {
            guard let value = value?.uppercased() else { return nil }
            guard details.fromSource.contains(field) else { return value }
            return String(localized: "\(value) (source)",
                          comment: "Info panel: a codec or container of the source file, shown while the server transcodes")
        }
        let candidates: [(String, String?)] = [
            (String(localized: "Player"), details.engine),
            (String(localized: "Stream"), delivery),
            (String(localized: "Container", comment: "Info panel: file container row label"), format(details.container, .container)),
            (String(localized: "Video"), format(details.videoCodec, .videoCodec)),
            (String(localized: "Audio"), format(details.audioCodec, .audioCodec)),
            (String(localized: "Resolution", comment: "Info panel: picture size row label"), details.resolution),
            (String(localized: "Range", comment: "Info panel: dynamic range row label (HDR10, Dolby Vision, SDR)"),
             details.dynamicRange),
            (String(localized: "Decoding", comment: "Info panel: hardware or software decode row label"), details.decodePath),
            (String(localized: "Dropped frames", comment: "Info panel: dropped video frames row label"),
             details.droppedFrames.map(String.init))
        ]
        return candidates.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return Row(label: label, value: value)
        }
    }
}

/// The Info tab's panel: the same dark panel as the other menus
/// (`MPVMenuPanel`), with nothing to pick, so focus stays on the tab and
/// Menu or Select on Info closes it.
struct MPVInfoPanel: View {
    let content: MPVInfoContent

    var body: some View {
        HStack(alignment: .top, spacing: 48) {
            VStack(alignment: .leading, spacing: 10) {
                Text(content.title)
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(2)
                if let subtitle = content.subtitle {
                    Text(subtitle)
                        .font(.system(size: 26, weight: .semibold))
                        .lineLimit(1)
                }
                if let meta = content.meta {
                    Text(meta)
                        .font(.system(size: 22, weight: .medium))
                        .opacity(0.6)
                }
                if let overview = content.overview {
                    Text(overview)
                        .font(.system(size: 24))
                        .opacity(0.85)
                        .lineLimit(7)
                        .padding(.top, 6)
                }
            }
            .frame(width: 760, alignment: .leading)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                ForEach(content.rows) { row in
                    GridRow {
                        Text(row.label).opacity(0.6)
                        Text(row.value).lineLimit(2)
                    }
                }
            }
            .font(.system(size: 22, weight: .medium))
            .frame(width: 520, alignment: .leading)
        }
        .padding(28)
        .foregroundStyle(MPVMenuPanel.ink)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(MPVMenuPanel.fill))
        .accessibilityElement(children: .combine)
    }
}
