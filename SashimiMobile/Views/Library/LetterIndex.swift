import SwiftUI

/// The letters down the right edge of a library sorted by name. A tap or a
/// drag goes to a letter, shown large beside the finger, as on Android and in
/// Contacts.
struct LetterIndex: View {
    let letters: [String]
    let onLetter: (String) -> Void

    @State private var touched: String?
    @State private var touchY: CGFloat = 0
    /// Where VoiceOver's swipes are.
    @State private var spoken = 0

    /// The letters stay within the grid's edge padding, off the covers; a
    /// finger may be a little further in.
    static let width: CGFloat = 16
    static let touchWidth: CGFloat = 26
    private static let tallestSlot: CGFloat = 22
    private static let shortestLabel: CGFloat = 13
    private static let bubble: CGFloat = 56

    var body: some View {
        GeometryReader { geometry in
            let height = min(geometry.size.height - 16, Self.tallestSlot * CGFloat(letters.count))
            strip(height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        // The bubble hangs out to the left of it.
        .frame(width: Self.touchWidth)
        .sensoryFeedback(.selection, trigger: touched) { _, new in new != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Jump to Letter")
        .accessibilityValue(letters[min(spoken, letters.count - 1)])
        .accessibilityAdjustableAction { direction in
            spoken = max(0, min(letters.count - 1, spoken + (direction == .increment ? 1 : -1)))
            onLetter(letters[spoken])
        }
    }

    private func strip(height: CGFloat) -> some View {
        let step = Self.labelStep(height: height, count: letters.count)
        return VStack(spacing: 0) {
            ForEach(Array(letters.enumerated()), id: \.element) { index, letter in
                Group {
                    if Self.isLabel(index, step: step, count: letters.count) {
                        Text(letter).font(.system(size: 11, weight: letter == touched ? .bold : .semibold)).fixedSize()
                    } else {
                        Circle().frame(width: 3, height: 3)
                    }
                }
                .foregroundStyle(letter == touched ? MobileColors.accentText : MobileColors.textSecondary)
                .frame(width: Self.width, height: max(0, height) / CGFloat(letters.count))
            }
        }
        .frame(width: Self.touchWidth, alignment: .trailing)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    touchY = drag.location.y
                    let letter = letters[Self.index(at: drag.location.y, height: height, count: letters.count)]
                    guard letter != touched else { return }
                    touched = letter
                    onLetter(letter)
                }
                .onEnded { _ in touched = nil }
        )
        .overlay(alignment: .topTrailing) {
            if let touched {
                Text(touched)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: Self.bubble, height: Self.bubble)
                    .background(Circle().fill(MobileColors.accent))
                    .fixedSize()
                    .offset(x: -Self.touchWidth - 8, y: min(max(0, touchY - Self.bubble / 2), max(0, height - Self.bubble)))
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Layout

    /// Every how many letters one is written out; the others are dots (a
    /// landscape iPhone).
    static func labelStep(height: CGFloat, count: Int) -> Int {
        guard height > 0 else { return count }
        return max(1, Int((shortestLabel * CGFloat(count) / height).rounded(.up)))
    }

    /// The last one always is, and none right before it.
    static func isLabel(_ index: Int, step: Int, count: Int) -> Bool {
        index == count - 1 || (index % step == 0 && count - 1 - index >= step)
    }

    /// Past either end is the first or last letter.
    static func index(at y: CGFloat, height: CGFloat, count: Int) -> Int {
        guard height > 0 else { return 0 }
        return max(0, min(count - 1, Int(y / height * CGFloat(count))))
    }
}
