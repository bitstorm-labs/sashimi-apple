import SwiftUI

/// Mockup 2: above the scrub head, the head's thumbnail with its time on it,
/// or the time alone when the title has no trickplay (Plex, or Jellyfin
/// without tiles). The chapter label goes under the bar, drawn by
/// `MPVTransportBar`. It draws only; it never handles input.
struct MPVScrubPreview: View {
    let tile: CGImage?
    /// The title has trickplay: show the frame (grey until its sheet loads).
    let info: TrickplayInfo?
    let time: String
    let ink: Color

    static let frameWidth: CGFloat = 448
    /// Room for a 16:9 frame; content sits at the bottom, just above the bar.
    static let height: CGFloat = 260

    var body: some View {
        Group {
            if let info {
                frame(aspect: CGFloat(info.width) / CGFloat(max(info.height, 1)))
            } else {
                timeLabel
            }
        }
        .frame(width: Self.frameWidth, height: Self.height, alignment: .bottom)
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    private var timeLabel: some View {
        Text(time)
            .font(.system(size: 30, weight: .semibold).monospacedDigit())
    }

    private func frame(aspect: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Color(red: 0x5F / 255, green: 0x5E / 255, blue: 0x5A / 255)
            if let tile {
                Image(decorative: tile, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
            timeLabel
                .padding(.bottom, 10)
        }
        .frame(width: Self.frameWidth, height: min(Self.frameWidth / max(aspect, 0.1), Self.height))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ink, lineWidth: 2))
    }
}
