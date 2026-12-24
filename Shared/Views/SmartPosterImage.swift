import SwiftUI
import NukeUI

// Smart image that tries multiple item IDs until one works
// For each item ID, tries specified image types in order
struct SmartPosterImage: View {
    let itemIds: [String]
    let maxWidth: Int
    var imageTypes: [String] = ["Primary", "Thumb"]
    var contentMode: ContentMode = .fill
    var serverURL: URL?
    var serverID: String?
    /// Item whose image tags describe the `itemIds` (itself and/or its
    /// parents); see `BaseItemDto.imageTag(for:itemId:)`.
    var tagSource: BaseItemDto?

    @State private var currentIndex: Int = 0
    @State private var currentTypeIndex: Int = 0
    @State private var loadFailed: Bool = false
    @State private var attemptId = UUID()

    private var currentURL: URL? {
        guard currentIndex < itemIds.count, currentTypeIndex < imageTypes.count,
              let server = resolvedServerURL else { return nil }
        let itemId = itemIds[currentIndex]
        let type = imageTypes[currentTypeIndex]
        return SessionManager.shared.screenClient(forServerID: serverID).syncImageURL(
            itemId: itemId,
            imageType: type,
            maxWidth: maxWidth,
            tag: tagSource?.imageTag(for: type, itemId: itemId),
            serverURL: server
        )
    }

    /// nil: no image to ask for (a saved server that is gone).
    private var resolvedServerURL: URL?? {
        ImageServerResolution.resolve(serverURL: serverURL, serverID: serverID,
                                      servers: SessionManager.shared.servers).urlArgument
    }

    /// What the fallback walk below starts from. A reused view (a recycled
    /// grid cell, a row refreshed with other items) gets new inputs but keeps
    /// its @State, so it showed the last item's placeholder for good.
    private var inputs: [String] {
        // Built step by step: as one `+` chain the tvOS compiler gave up type-checking it.
        var key: [String] = itemIds
        key.append("|")
        key.append(contentsOf: imageTypes)
        let server: [String] = ["|", serverID ?? "", serverURL?.absoluteString ?? "", String(maxWidth)]
        key.append(contentsOf: server)
        return key
    }

    private var currentRequest: ImageRequest? {
        guard let currentURL else { return nil }
        return SashimiImagePipeline.request(url: currentURL, serverID: serverID)
    }

    var body: some View {
        Group {
            if loadFailed {
                placeholderView
            } else if currentRequest != nil {
                LazyImage(request: currentRequest) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else if state.error != nil {
                        Color.clear
                            .task(id: attemptId) {
                                advanceToNext()
                            }
                    } else {
                        Rectangle()
                            .fill(.gray.opacity(0.2))
                            .overlay { ProgressView() }
                    }
                }
                .pipeline(SashimiImagePipeline.shared)
                .id("\(currentIndex)-\(currentTypeIndex)-\(attemptId)")
            } else {
                placeholderView
            }
        }
        .onChange(of: inputs) { _, _ in
            currentTypeIndex = 0
            loadFailed = false
            attemptId = UUID()
            currentIndex = 0
        }
    }

    private func advanceToNext() {
        // Add small delay before fallback to allow slow images to load
        let attempt = attemptId
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await MainActor.run {
                // The inputs changed meanwhile: this failure was the old item's.
                guard attemptId == attempt else { return }
                // Try next image type for current item
                if currentTypeIndex < imageTypes.count - 1 {
                    currentTypeIndex += 1
                    attemptId = UUID()
                    return
                }

                // Move to next item ID, reset to first image type
                if currentIndex < itemIds.count - 1 {
                    currentIndex += 1
                    currentTypeIndex = 0
                    attemptId = UUID()
                } else {
                    loadFailed = true
                }
            }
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
