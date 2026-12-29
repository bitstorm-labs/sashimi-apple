import AVFoundation
import SwiftUI

/// Where playback is, read from the player (or fixed, for previews and tests).
struct PlaybackSnapshot: Equatable {
    var current: Double
    var duration: Double
    var isPlaying: Bool
    var rate: Float

    static let empty = PlaybackSnapshot(current: 0, duration: 0, isPlaying: false, rate: 1)

    @MainActor
    static func read(_ player: AVPlayer?) -> PlaybackSnapshot {
        guard let player else { return .empty }
        let duration = player.currentItem?.duration
        let total = (duration?.isValid == true && duration?.isIndefinite == false) ? duration?.seconds ?? 0 : 0
        let current = player.currentTime().seconds
        return PlaybackSnapshot(
            current: current.isFinite ? max(0, current) : 0,
            duration: total.isFinite ? max(0, total) : 0,
            isPlaying: player.timeControlStatus != .paused,
            rate: player.rate
        )
    }

    var remaining: Double { max(0, duration - current) }

    /// "4:05" or "1:02:09".
    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.isFinite ? max(0, seconds) : 0)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

/// The scrubber fed from the player: where playback is, the title's chapters
/// and its scrubbing pictures.
struct MobilePlayerTimeline: View {
    @ObservedObject var viewModel: PlayerViewModel
    let item: BaseItemDto
    let isOffline: Bool
    let previewWidth: CGFloat
    let fixedSnapshot: PlaybackSnapshot?
    let fixedDragTime: Double?
    let onScrubbing: (Bool) -> Void
    let onPreview: (Bool) -> Void
    let onSeek: (Double) -> Void
    @StateObject private var loader: TrickplayLoader

    init(
        viewModel: PlayerViewModel, item: BaseItemDto, isOffline: Bool, previewWidth: CGFloat,
        fixedSnapshot: PlaybackSnapshot?, fixedDragTime: Double?,
        onScrubbing: @escaping (Bool) -> Void, onPreview: @escaping (Bool) -> Void, onSeek: @escaping (Double) -> Void
    ) {
        self.viewModel = viewModel
        self.item = item
        self.isOffline = isOffline
        self.previewWidth = previewWidth
        self.fixedSnapshot = fixedSnapshot
        self.fixedDragTime = fixedDragTime
        self.onScrubbing = onScrubbing
        self.onPreview = onPreview
        self.onSeek = onSeek
        _loader = StateObject(wrappedValue: TrickplayLoader(client: viewModel.client))
    }

    /// Nil for a title the server made none for, and for a download that came
    /// without: it never asks the server.
    private var preview: ScrubPreviewSource? {
        if isOffline {
            return viewModel.offlinePictures.map {
                ScrubPreviewSource(loader: loader, itemId: item.id, mediaSourceId: item.id, info: $0.info, folder: $0.folder)
            }
        }
        let source = viewModel.currentMediaSource?.id ?? item.id
        guard let info = TrickplayChoice.info(for: item, mediaSourceId: source) else { return nil }
        return ScrubPreviewSource(loader: loader, itemId: item.id, mediaSourceId: source, info: info)
    }

    var body: some View {
        let chapters = item.playerChapters
        let preview = preview
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            PlayerScrubber(
                snapshot: fixedSnapshot ?? PlaybackSnapshot.read(viewModel.player),
                itemID: item.id,
                chapters: chapters,
                preview: preview,
                previewWidth: previewWidth,
                fixedDragTime: fixedDragTime,
                onScrubbing: onScrubbing,
                onPreview: onPreview,
                onSeek: onSeek
            )
        }
    }
}

/// A full-width, draggable timeline: elapsed on the left, time remaining on
/// the right, and the chapter between them, which opens the list of chapters.
/// While dragging, the labels follow the finger, the picture there floats over
/// it, and the seek is made on release, so a scrub is one seek rather than
/// hundreds.
struct PlayerScrubber: View {
    let snapshot: PlaybackSnapshot
    /// The title playing: a swipe in one says nothing about the next.
    var itemID: String?
    var chapters: [EngineChapter] = []
    /// The title's scrubbing pictures; nil when the server has none.
    var preview: ScrubPreviewSource?
    var previewWidth: CGFloat = 200
    /// true while the finger is down, so the overlay stays up meanwhile.
    var onScrubbing: (Bool) -> Void = { _ in }
    /// true while a picture floats over the bar.
    var onPreview: (Bool) -> Void = { _ in }
    let onSeek: (Double) -> Void

    @State private var dragTime: Double?
    /// The last VoiceOver swipe on the bar.
    @State private var adjustment: ScrubberAdjustment?
    /// Falls back to false when the system takes the touch away, which ends
    /// the drag without `onEnded`.
    @GestureState private var isTouching = false

    init(
        snapshot: PlaybackSnapshot, itemID: String? = nil, chapters: [EngineChapter] = [], preview: ScrubPreviewSource? = nil,
        previewWidth: CGFloat = 200, fixedDragTime: Double? = nil,
        onScrubbing: @escaping (Bool) -> Void = { _ in }, onPreview: @escaping (Bool) -> Void = { _ in },
        onSeek: @escaping (Double) -> Void
    ) {
        self.snapshot = snapshot
        self.itemID = itemID
        // The file can be shorter than the server says the title is.
        self.chapters = chapters.filter { $0.isWithin(seconds: snapshot.duration) }
        self.preview = preview
        self.previewWidth = previewWidth
        self.onScrubbing = onScrubbing
        self.onPreview = onPreview
        self.onSeek = onSeek
        _dragTime = State(initialValue: fixedDragTime)
    }

    private var shownTime: Double { dragTime ?? snapshot.current }

    private var fraction: Double {
        guard snapshot.duration > 0 else { return 0 }
        return min(max(shownTime / snapshot.duration, 0), 1)
    }

    private var trackHeight: CGFloat { dragTime == nil ? 4 : 6 }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                        .frame(height: trackHeight)
                    Capsule().fill(MobileColors.accent)
                        .frame(width: width * fraction, height: trackHeight)
                    ForEach(PlayerTransportText.chapterFractions(chapters, duration: snapshot.duration), id: \.self) { start in
                        Rectangle().fill(.black.opacity(0.6))
                            .frame(width: 2, height: trackHeight)
                            .offset(x: width * start - 1)
                    }
                    Circle().fill(.white)
                        .frame(width: dragTime == nil ? 14 : 20, height: dragTime == nil ? 14 : 20)
                        .shadow(color: .black.opacity(0.3), radius: 2)
                        .offset(x: width * fraction - (dragTime == nil ? 7 : 10))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(dragGesture(width: width))
                .overlay(alignment: .bottomLeading) { previewPicture(barWidth: width) }
            }
            .frame(height: 24)
            .animation(.easeOut(duration: 0.12), value: dragTime == nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue(ScrubberAdjustment.spokenPosition(snapshot, after: adjustment))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjust(by: ScrubberAdjustment.step)
                case .decrement: adjust(by: -ScrubberAdjustment.step)
                @unknown default: break
                }
            }

            labels
        }
        .disabled(snapshot.duration <= 0)
        .onChange(of: snapshot.current) { _, current in adjustment = adjustment?.following(current) }
        .onChange(of: itemID) { adjustment = nil }
        .onChange(of: isTouching) { _, touching in
            guard !touching, dragTime != nil else { return }
            endDrag()
        }
        .onChange(of: dragTime != nil && preview != nil, initial: true) { _, shows in onPreview(shows) }
        .onDisappear { onPreview(false) }
    }

    private func adjust(by seconds: Double) {
        guard let next = ScrubberAdjustment.after(adjustment, by: seconds, from: snapshot) else { return }
        adjustment = next
        onSeek(next.target)
    }

    private var labels: some View {
        HStack(spacing: 12) {
            time(PlaybackSnapshot.format(shownTime))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let current = PlayerTransportText.chapterIndex(at: shownTime, chapters: chapters) {
                PlayerChapterMenu(chapters: chapters, current: current, onPick: onSeek)
                    .equatable()
                    .layoutPriority(1)
            }
            time("-" + PlaybackSnapshot.format(max(0, snapshot.duration - shownTime)))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func time(_ text: String) -> some View {
        Text(text)
            .font(MobileTypography.scaled(12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
    }

    /// Centred over the finger, kept inside the bar's ends.
    @ViewBuilder private func previewPicture(barWidth: CGFloat) -> some View {
        if let dragTime, let preview {
            ScrubPreviewPicture(source: preview, seconds: dragTime, width: previewWidth)
                .offset(
                    x: PlayerTransportText.labelOffset(
                        headX: barWidth * fraction, labelWidth: previewWidth, barWidth: barWidth
                    ),
                    y: -34
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard let time = Self.time(atX: value.location.x, width: width, duration: snapshot.duration) else { return }
                if dragTime == nil { onScrubbing(true) }
                dragTime = time
            }
            .onEnded { value in
                // From the release itself: `isTouching` may have ended the
                // drag already, whichever SwiftUI reports first.
                if let time = Self.time(atX: value.location.x, width: width, duration: snapshot.duration) { onSeek(time) }
                endDrag()
            }
    }

    /// The time under a finger, held to the bar's ends; nil with nothing to
    /// scrub in.
    static func time(atX x: CGFloat, width: CGFloat, duration: Double) -> Double? {
        guard duration > 0, width > 0 else { return nil }
        return min(max(x / width, 0), 1) * duration
    }

    private func endDrag() {
        dragTime = nil
        adjustment = nil
        onScrubbing(false)
    }
}

/// A VoiceOver swipe up or down on the bar, ten seconds each (#943). Quick
/// swipes add up: until the player has got to the last one's place, the next
/// goes on from there rather than from where the picture still is.
struct ScrubberAdjustment: Equatable {
    static let step = 10.0
    /// A seek that never lands (another one took over) stops counting.
    private static let landsWithin: TimeInterval = 10
    /// How near counts as there: exact seeks, read twice a second.
    private static let near = 2.0

    let target: Double
    private let made: Date
    private var hasLanded = false

    /// Nil when the length isn't known: there is nothing to move along.
    static func after(_ last: Self?, by seconds: Double, from snapshot: PlaybackSnapshot, now: Date = Date()) -> Self? {
        guard snapshot.duration > 0 else { return nil }
        let last = last?.following(snapshot.current, now: now)
        let base = last.flatMap { $0.hasLanded ? nil : $0.target } ?? snapshot.current
        return Self(target: min(max(base + seconds, 0), snapshot.duration), made: now)
    }

    private init(target: Double, made: Date) {
        self.target = target
        self.made = made
    }

    /// The swipe once the player is at `current`. Nil when it is over: it
    /// never landed, or the player has since gone back or left its minute.
    func following(_ current: Double, now: Date = Date()) -> Self? {
        var next = self
        if abs(current - target) <= Self.near { next.hasLanded = true }
        guard next.hasLanded else { return now.timeIntervalSince(made) < Self.landsWithin ? next : nil }
        let wentBack = current < target - Self.near
        let leftItsMinute = current > target && Int(current) / 60 != Int(target) / 60
        return wentBack || leftItsMinute ? nil : next
    }

    /// "12 minutes, 40 seconds of 45 minutes". While it plays, whole minutes:
    /// the seconds would have VoiceOver talk through the title. A swipe says
    /// exactly where it went.
    @MainActor static func spokenPosition(_ snapshot: PlaybackSnapshot, after last: Self?, now: Date = Date()) -> String {
        var seconds = Int(snapshot.current)
        if let last = last?.following(snapshot.current, now: now), !last.hasLanded || snapshot.isPlaying {
            seconds = Int(last.target)
        } else if snapshot.isPlaying {
            seconds -= seconds % 60
        }
        return SpokenText.position(Double(seconds), of: snapshot.duration)
    }
}

/// The chapter playing now, or the one under the finger while scrubbing. A
/// tap lists them all, each with where it starts; picking one goes there.
/// Equatable so the timeline's twice-a-second refresh leaves an open list be.
struct PlayerChapterMenu: View, Equatable {
    let chapters: [EngineChapter]
    let current: Int
    let onPick: (Double) -> Void

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.chapters == other.chapters && one.current == other.current
    }

    var body: some View {
        Menu {
            ForEach(chapters.indices, id: \.self) { index in
                Button {
                    onPick(chapters[index].startSeconds)
                } label: {
                    if index == current { Image(systemName: "checkmark") }
                    Text(PlayerTransportText.chapterName(index: index, chapters: chapters))
                    Text(PlaybackSnapshot.format(chapters[index].startSeconds))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(PlayerTransportText.chapterName(index: current, chapters: chapters))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
            .font(MobileTypography.scaled(12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            // A finger's worth of height without moving the row.
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .padding(.vertical, -12)
        // First to last, though the list opens upwards.
        .menuOrder(.fixed)
        .accessibilityLabel("Chapters")
        .accessibilityValue(PlayerTransportText.chapterName(index: current, chapters: chapters))
    }
}

/// What `TrickplayLoader` needs to know about the title on screen.
struct ScrubPreviewSource {
    let loader: TrickplayLoader
    let itemId: String
    let mediaSourceId: String
    let info: TrickplayInfo
    /// Where they are, for a download.
    var folder: URL?
}

/// The picture at the scrubbed position with its time on it, grey until its
/// sheet has loaded, as on Apple TV.
private struct ScrubPreviewPicture: View {
    let source: ScrubPreviewSource
    let seconds: Double
    let width: CGFloat
    @ObservedObject private var loader: TrickplayLoader

    init(source: ScrubPreviewSource, seconds: Double, width: CGFloat) {
        self.source = source
        self.seconds = seconds
        self.width = width
        _loader = ObservedObject(wrappedValue: source.loader)
    }

    private var height: CGFloat {
        width * CGFloat(source.info.height) / CGFloat(source.info.width)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(white: 0.36)
            if let tile = loader.tile {
                Image(decorative: tile, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
            Text(PlaybackSnapshot.format(seconds))
                .font(MobileTypography.scaled(14, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.bottom, 6)
        }
        // A tall picture (a phone video) is cropped to the height of a square.
        .frame(width: width, height: min(height, width))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.6), radius: 6)
        .onAppear {
            loader.configure(itemId: source.itemId, mediaSourceId: source.mediaSourceId, info: source.info, folder: source.folder)
            loader.show(headSeconds: seconds)
        }
        .onChange(of: seconds) { _, seconds in loader.show(headSeconds: seconds) }
        .onDisappear { loader.endScrub() }
    }
}
