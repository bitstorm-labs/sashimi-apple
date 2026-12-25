import CoreGraphics
import Foundation
import Nuke

/// Loads the trickplay sheet the scrub head needs and crops the head's
/// thumbnail out of it. One sheet is held at a time: moving within it never
/// asks the server again, and a sheet that failed is retried on the next
/// scrub (`endScrub()` forgets failures). With no `TrickplayInfo` (Plex, or a
/// Jellyfin title without tiles) it never makes a request.
@MainActor
final class TrickplayLoader: ObservableObject {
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

    init(client: any PlayerServerClient, fetchSheet: @escaping FetchSheet = TrickplayLoader.pipelineFetch) {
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

    /// The scrub ended: a sheet that failed in it may be tried again next time.
    func endScrub() {
        failedSheets = []
        wanted = nil
    }

    /// Shows the head's thumbnail. Nothing changes (and nothing redraws)
    /// while the head stays on the same thumbnail.
    func show(headSeconds: Double) {
        guard let info, let itemId,
              let target = TrickplayTile.locate(seconds: headSeconds, info: info) else {
            wanted = nil
            if tile != nil { tile = nil }
            return
        }
        guard target != wanted else { return }
        wanted = target
        if let sheet, sheet.index == target.sheetIndex {
            // Back on the held sheet: a load for the one just left is moot.
            cancelLoad()
            tile = Self.crop(sheet.image, target, info)
            return
        }
        if tile != nil { tile = nil }
        guard loadingSheet != target.sheetIndex, !failedSheets.contains(target.sheetIndex) else { return }
        cancelLoad()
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

    private func cancelLoad() {
        loadTask?.cancel()
        loadingSheet = nil
    }

    private func finish(_ image: CGImage?, sheetIndex: Int, generation: Int) {
        guard generation == self.generation, loadingSheet == sheetIndex else { return }
        loadingSheet = nil
        guard let image else {
            failedSheets.insert(sheetIndex)
            // The fetch swallows its error; without this a 401 is invisible.
            PlayerDiagnostics.failure(.tracks, ["phase=trickplay-sheet", PlayerDiagnostics.field("sheet", sheetIndex)])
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
