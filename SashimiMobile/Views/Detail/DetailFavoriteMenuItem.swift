import SwiftUI

/// Add to / Remove from Favorites in a title page's More menu, worded and
/// drawn as on tvOS. Pages leave it out for a server without favorites.
struct DetailFavoriteMenuItem: View {
    @ObservedObject var model: DetailContentModel

    var body: some View {
        Button {
            Task { await model.toggleFavorite() }
        } label: {
            Label(
                model.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: model.isFavorite ? "heart.fill" : "heart"
            )
        }
        .disabled(model.isSendingFavorite)
    }
}
