import SwiftUI

extension MediaDetailView {
    // MARK: - Cast
    func castSection(_ people: [PersonInfo]) -> some View {
        let cast = PersonInfo.sortedForDisplay(people)

        return VStack(alignment: .leading, spacing: 16) {
            Text("Cast & Crew")
                .font(.headline)
                .foregroundStyle(SashimiTheme.textPrimary)
                .padding(.horizontal, 60)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    // Person pages (filmography) are Jellyfin's: on Plex
                    // the cards stay focusable but open nothing.
                    let opensPerson = capabilities.personFilmography
                    ForEach(cast) { person in
                        CastCard(person: person, serverID: serverID, opensPerson: opensPerson) {
                            guard opensPerson else { return }
                            showingPersonDetail = person
                        }
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 20)
            }
            .focusSection()
        }
    }
}
