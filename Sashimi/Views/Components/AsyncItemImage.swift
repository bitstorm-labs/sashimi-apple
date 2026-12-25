import SwiftUI
import NukeUI

struct AsyncItemImage: View {
    let itemId: String
    let imageType: String
    let maxWidth: Int
    var contentMode: ContentMode = .fill
    var fallbackImageTypes: [String] = []
    var serverID: String?
    /// The item whose image tags describe `itemId`'s images (the item itself,
    /// or a child such as the episode whose series backdrop is shown). Each
    /// fallback type gets its own tag, so a changed server image busts the cache.
    var tagSource: BaseItemDto?
    /// Called once every image type has failed, so a caller can show something else.
    var onLoadFailed: (() -> Void)?

    @State private var currentTypeIndex: Int = 0
    @State private var loadFailed: Bool = false
    @State private var attemptId = UUID()

    private var allImageTypes: [String] {
        [imageType] + fallbackImageTypes
    }

    private var currentURL: URL? {
        guard currentTypeIndex < allImageTypes.count else { return nil }
        return Self.url(
            itemId: itemId, imageType: allImageTypes[currentTypeIndex], maxWidth: maxWidth,
            serverID: serverID, tagSource: tagSource
        )
    }

    /// nil: no image to ask for. A saved server this device no longer has
    /// used to fall back to the active server, asking it for ids it never had.
    static func url(itemId: String, imageType: String, maxWidth: Int, serverID: String?, tagSource: BaseItemDto?) -> URL? {
        guard let server = ImageServerResolution.resolve(
            serverURL: nil, serverID: serverID, servers: SessionManager.shared.servers
        ).urlArgument else { return nil }
        return SessionManager.shared.currentClient.syncImageURL(
            itemId: itemId,
            imageType: imageType,
            maxWidth: maxWidth,
            tag: tagSource?.imageTag(for: imageType, itemId: itemId),
            serverURL: server
        )
    }

    /// What the fallback walk starts from; see SmartPosterImage.inputs.
    private var inputs: [String] {
        var key: [String] = [itemId]
        key.append(contentsOf: allImageTypes)
        let server: [String] = ["|", serverID ?? "", String(maxWidth)]
        key.append(contentsOf: server)
        return key
    }

    var body: some View {
        Group {
            if loadFailed {
                placeholderView
            } else if let url = currentURL {
                LazyImage(request: SashimiImagePipeline.request(url: url, serverID: serverID)) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else if state.error != nil {
                        Color.clear
                            .task(id: attemptId) {
                                advanceToNextType()
                            }
                    } else {
                        Rectangle()
                            .fill(.gray.opacity(0.2))
                            .overlay { ProgressView() }
                    }
                }
                .pipeline(SashimiImagePipeline.shared)
                .id("\(currentTypeIndex)-\(attemptId)")
            } else {
                placeholderView
            }
        }
        .onChange(of: inputs) { _, _ in
            currentTypeIndex = 0
            loadFailed = false
            attemptId = UUID()
        }
    }

    private func advanceToNextType() {
        if currentTypeIndex < allImageTypes.count - 1 {
            currentTypeIndex += 1
            attemptId = UUID()
        } else {
            loadFailed = true
            onLoadFailed?()
        }
    }

    private var placeholderView: some View {
        Rectangle()
            .fill(.gray.opacity(0.3))
            .overlay {
                Image(systemName: tagSource?.placeholderSymbol ?? "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.gray)
            }
    }
}
