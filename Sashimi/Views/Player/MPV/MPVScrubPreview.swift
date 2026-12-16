import Nuke
import SwiftUI

/// Loads the trickplay sheet the scrub head needs and crops the head's
/// thumbnail out of it. One sheet is held at a time: moving within it never
/// asks the server again, and a sheet that failed is not retried until the
/// item, source or resolution changes. With no `TrickplayInfo` (Plex, or a
/// Jellyfin title without tiles) it never makes a request.
@MainActor
final class MPVTrickplayLoader: ObservableObject {
    typealias FetchSheet = @MainActor (URLRequest) async -> CGImage?

    /// The head's thumbnail; nil while its sheet loads or when there is none.
    @Published private(set) var tile: CGImage?
    private(set) var info: TrickplayInfo?
    /// The sheet load in flight (or the last one), for tests to await.
    private(set) var loadTask: Task<Void, Never>?

    private let client: any PlayerServerClient
    private let fetchSheet: FetchSheet
    private var itemId: String?
    private var mediaSourceId: String?
    private var sheet: (index: Int, image: CGImage)?
    private var loadingSheet: Int?
    private var failedSheets: Set<Int> = []
    private var wanted: TrickplayTile?
    /// Bumped on every reconfigure, so a late answer for the old title is dropped.
    private var generation = 0

    init(client: any PlayerServerClient, fetchSheet: @escaping FetchSheet = MPVTrickplayLoader.pipelineFetch) {
        self.client = client
        self.fetchSheet = fetchSheet
    }

    /// Through the shared pipeline: its cache and certificate trust. The
    /// request already carries the token header, so the loader adds none.
    static func pipelineFetch(_ request: URLRequest) async -> CGImage? {
        try? await SashimiImagePipeline.shared.image(for: ImageRequest(urlRequest: request)).cgImage
    }

    /// The title, source and resolution being scrubbed; a change drops the
    /// held sheet. Calling it again with the same values does nothing.
    func configure(itemId: String?, mediaSourceId: String?, info: TrickplayInfo?) {
        guard itemId != self.itemId || mediaSourceId != self.mediaSourceId || info != self.info else { return }
        loadTask?.cancel()
        generation += 1
        self.itemId = itemId
        self.mediaSourceId = mediaSourceId
        self.info = info
        sheet = nil
        loadingSheet = nil
        failedSheets = []
        wanted = nil
        tile = nil
    }

    func show(headSeconds: Double) {
        guard let info, let itemId,
              let target = TrickplayTile.locate(seconds: headSeconds, info: info) else {
            tile = nil
            return
        }
        wanted = target
        if let sheet, sheet.index == target.sheetIndex {
            tile = Self.crop(sheet.image, target, info)
            return
        }
        tile = nil
        guard loadingSheet != target.sheetIndex, !failedSheets.contains(target.sheetIndex) else { return }
        loadTask?.cancel()
        loadingSheet = target.sheetIndex
        let index = target.sheetIndex
        let source = mediaSourceId ?? itemId
        let generation = generation
        loadTask = Task { [weak self, client, fetchSheet] in
            let request = await client.trickplayTileRequest(
                itemId: itemId, mediaSourceId: source, width: info.width, sheetIndex: index
            )
            var image: CGImage?
            if let request, !Task.isCancelled { image = await fetchSheet(request) }
            guard !Task.isCancelled else { return }
            self?.finish(image, sheetIndex: index, generation: generation)
        }
    }

    private func finish(_ image: CGImage?, sheetIndex: Int, generation: Int) {
        guard generation == self.generation, loadingSheet == sheetIndex else { return }
        loadingSheet = nil
        guard let image else {
            failedSheets.insert(sheetIndex)
            return
        }
        sheet = (sheetIndex, image)
        if let wanted, let info, wanted.sheetIndex == sheetIndex {
            tile = Self.crop(image, wanted, info)
        }
    }

    private static func crop(_ sheet: CGImage, _ tile: TrickplayTile, _ info: TrickplayInfo) -> CGImage? {
        let rect = CGRect(x: tile.column * info.width, y: tile.row * info.height, width: info.width, height: info.height)
        guard CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height).contains(rect) else { return nil }
        return sheet.cropping(to: rect)
    }
}

/// Mockup 2: the thumbnail at the scrub head (when the title has trickplay),
/// the head's time and the chapter it falls in. Drawn by `MPVTransportBar`
/// above the head; it never handles input.
struct MPVScrubPreview: View {
    let tile: CGImage?
    /// The title has trickplay: show the frame (grey until its sheet loads).
    let info: TrickplayInfo?
    let time: String
    let chapter: String?
    let ink: Color

    static let frameWidth: CGFloat = 448
    /// Room for the frame, the time and the chapter; content sits at the bottom.
    static let height: CGFloat = 360

    var body: some View {
        VStack(spacing: 8) {
            if let info {
                frame(aspect: CGFloat(info.width) / CGFloat(max(info.height, 1)))
            }
            Text(time)
                .font(.system(size: 30, weight: .semibold).monospacedDigit())
            if let chapter {
                Text(chapter)
                    .font(.system(size: 24, weight: .medium))
                    .lineLimit(1)
                    .opacity(0.8)
            }
        }
        .frame(width: Self.frameWidth, height: Self.height, alignment: .bottom)
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    private func frame(aspect: CGFloat) -> some View {
        ZStack {
            Color(red: 0x5F / 255, green: 0x5E / 255, blue: 0x5A / 255)
            if let tile {
                Image(decorative: tile, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: Self.frameWidth, height: Self.frameWidth / max(aspect, 0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ink, lineWidth: 2))
    }
}
