import CoreImage
import UIKit

/// Loads the story's posters through the app's image pipeline, and reads a
/// poster's average colour for the poster card.
///
/// An unmatched title has no item id, and gets no request: the card shows a
/// palette tile with the name instead.
struct WrappedPosterLoader {
    private let client: JellyfinClient
    private let fetch: (URL) async -> UIImage?

    init(client: JellyfinClient = .shared,
         fetch: @escaping (URL) async -> UIImage? = WrappedPosterLoader.pipelineFetch) {
        self.client = client
        self.fetch = fetch
    }

    static func pipelineFetch(_ url: URL) async -> UIImage? {
        try? await SashimiImagePipeline.shared.image(for: SashimiImagePipeline.request(url: url))
    }

    func posterURL(for id: String?) async -> URL? {
        guard let id, !id.isEmpty else { return nil }
        return await client.imageURL(itemId: id, imageType: "Primary", maxWidth: 600)
    }

    func poster(for id: String?) async -> UIImage? {
        guard let url = await posterURL(for: id) else { return nil }
        return await fetch(url)
    }

    /// Every matched poster the story shows (show, top shows, movie), keyed by
    /// item id. Loaded once by the host, because the card views (and
    /// `ImageRenderer`) cannot wait for images themselves.
    func posters(for wrapped: Wrapped) async -> [String: UIImage] {
        var ids: [String] = []
        let candidates = [wrapped.showOfYear?.id] + wrapped.topShows.map(\.id) + [wrapped.movieOfYear?.id]
        for case let id? in candidates where !id.isEmpty && !ids.contains(id) {
            ids.append(id)
        }
        return await withTaskGroup(of: (String, UIImage?).self) { group in
            for id in ids {
                group.addTask { (id, await poster(for: id)) }
            }
            var loaded: [String: UIImage] = [:]
            for await (id, image) in group {
                if let image { loaded[id] = image }
            }
            return loaded
        }
    }

    /// The poster card's colours, or nil (its fixed colour) when its title is
    /// unmatched or the poster doesn't load.
    func posterColours(for wrapped: Wrapped, posters: [String: UIImage]? = nil) async -> WrappedThemeColors? {
        let id: String?
        switch WrappedPolicy.posterCard(for: wrapped) {
        case .showOfYear: id = wrapped.showOfYear?.id
        case .movieOfYear: id = wrapped.movieOfYear?.id
        default: id = nil
        }
        guard let id, !id.isEmpty else { return nil }
        let loaded: UIImage?
        if let cached = posters?[id] {
            loaded = cached
        } else {
            loaded = await poster(for: id)
        }
        return loaded.flatMap(Self.averageColour(of:)).map(WrappedPosterPalette.forPoster(average:))
    }

    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    // The average colour of an image (Core Image `CIAreaAverage`), 0...1 per
    // channel, as the RGB triple `WrappedPosterPalette.forPoster` takes.
    // swiftlint:disable:next large_tuple
    static func averageColour(of image: UIImage) -> (red: Double, green: Double, blue: Double)? {
        guard let input = CIImage(image: image),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                  kCIInputImageKey: input,
                  kCIInputExtentKey: CIVector(cgRect: input.extent),
              ]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }
}
