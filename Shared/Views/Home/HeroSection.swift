import SwiftUI

// MARK: - Hero Section
struct HeroSection: View {
    let slides: [HeroSlide]
    let libraryNames: [String: String]
    @Binding var currentIndex: Int
    /// The platform's sizes and colours. tvOS passes `.tv`, the original
    /// ten-foot values; iPad passes the same composition scaled down.
    let layout: HeroLayout
    /// Artwork owner for the image requests; nil means the active server.
    var serverID: String?
    /// True while the viewer is touching the hero (iPad), so it never rotates
    /// out from under a finger. Releasing restarts the full slide interval.
    var isPaused = false
    /// Artwork already on the device for a slide (the iPad's offline Home,
    /// built from downloads). When it returns an image the slide shows that
    /// instead of requesting server artwork; nil everywhere else.
    var localBackdrop: ((BaseItemDto) -> Image?)?

    @State private var autoAdvanceTimer: Timer?
    @State private var slideClock = HeroSlideClock()
    /// Between onAppear and onDisappear: the timer only runs while it is.
    @State private var isOnScreen = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverOn

    /// Seconds each hero item stays on screen before auto-advancing
    private let slideDuration: Double = 6

    /// Every fixed size below is the tvOS value times this (1 on tvOS).
    private var scale: CGFloat { layout.scale }

    private var safeIndex: Int {
        guard !slides.isEmpty else { return 0 }
        return min(currentIndex, slides.count - 1)
    }

    private var currentSlide: HeroSlide {
        slides[safeIndex]
    }

    /// Everything below reads the slide's item; a channel slide differs only in
    /// carrying the stamp that identifies it.
    private var currentItem: BaseItemDto {
        currentSlide.item
    }

    // Detect YouTube content by checking library name
    private var isYouTubeContent: Bool {
        guard let libraryName = libraryNames[currentItem.id] else { return false }
        return libraryName.lowercased().contains("youtube")
    }

    // Fallback image IDs for hero display - prefer series backdrop for episodes
    private var heroFallbackIds: [String] {
        var ids: [String] = []
        // A channel slide leads with the same art its card shows, so a YouTube
        // programme — not in the library-name map, so never detected as
        // YouTube below — gets its thumbnail instead of a missing backdrop.
        if currentSlide.channel != nil {
            ids.append(currentItem.channelArtwork.itemId)
        }
        if currentItem.type == .episode {
            // For YouTube: use episode thumbnail
            if isYouTubeContent {
                ids.append(currentItem.id)
            } else {
                // For regular episodes: try series first for high-res backdrop
                if let seriesId = currentItem.seriesId {
                    ids.append(seriesId)
                }
                if let seasonId = currentItem.seasonId {
                    ids.append(seasonId)
                }
                ids.append(currentItem.id)
            }
        } else {
            ids.append(currentItem.id)
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    // Image types for hero - YouTube uses episode thumbnail, others use Backdrop
    private var heroImageTypes: [String] {
        if currentSlide.channel != nil {
            let lead = currentItem.channelArtwork.imageType
            return [lead] + ["Backdrop", "Art", "Thumb", "Primary"].filter { $0 != lead }
        }
        if isYouTubeContent {
            // YouTube episodes have thumbnails as Primary or Thumb
            return ["Primary", "Thumb", "Backdrop"]
        }
        return ["Backdrop", "Art", "Thumb"]
    }

    // Display title (channel/series name for episodes, item name for movies)
    private var displayTitle: String {
        if currentItem.type == .episode {
            return (currentItem.seriesName ?? currentItem.name).cleanedYouTubeTitle
        }
        return currentItem.name
    }

    // VoiceOver accessibility description
    private var accessibilityDescription: String {
        var parts: [String] = []

        if currentItem.type == .episode {
            parts.append((currentItem.seriesName ?? currentItem.name).cleanedYouTubeTitle)
            parts.append(formatEpisodeInfo(currentItem))
        } else {
            parts.append(currentItem.name)
        }

        if let type = currentItem.type {
            parts.append(type.displayName)
        }

        if let year = currentItem.productionYear {
            parts.append(String(localized: "from \(year)", comment: "accessibility: release year of the featured title"))
        }

        if slides.count > 1 {
            parts.append(String(localized: "Item \(safeIndex + 1) of \(slides.count)"))
            parts.append(String(localized: "Swipe left or right to browse"))
        }

        return parts.joined(separator: ", ")
    }

    var body: some View {
        GeometryReader { geometry in
                ZStack(alignment: .bottomLeading) {
                    // Transparent base so the page gradient behind the hero shows
                    // through — a solid SashimiTheme.background fill read lighter
                    // than the rest of the screen (which fades to pure black).
                    Color.clear

                    // Backdrop image positioned on the right with soft left and
                    // bottom edges (`BackdropFade`, #765): no full-width wash over
                    // it; the text keeps the left scrim below, confined to the
                    // text column. The fade mask is applied to the IMAGE, not the 0.7-width
                    // container: a .fit image sizes to its fitted bounds (a 16:9
                    // backdrop fills ~0.5 of the hero width), so a container-
                    // relative ramp over the leftmost 25% never reached the
                    // image's actual left edge — leaving a harsh vertical line
                    // mid-hero. Image-relative, the ramp always covers the edge.
                    HStack(spacing: 0) {
                        Spacer()
                        heroImage(maxWidth: layout.imagePixelWidth(in: geometry.size))
                        // The top feathers on iPad, where the picture's top edge
                        // under the status bar was a hard line (#787); not on
                        // tvOS (see `HeroLayout.fadesImageTop`).
                        .backdropFade(fadesTop: layout.fadesImageTop)
                        .id(currentItem.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .frame(
                            width: layout.imageWidth(in: geometry.size),
                            height: geometry.size.height
                        )
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.6), value: currentItem.id)
                    }

                    // Left text scrim: black (not charcoal) so the text area
                    // matches the page's fade-to-black rather than reading lighter.
                    // The title is white with a shadow, so a light scrim isn't
                    // needed for legibility over the dark background.
                    HStack(spacing: 0) {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.5), location: 0.0),
                                .init(color: .black.opacity(0.4), location: 0.6),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geometry.size.width * 0.35)
                        Spacer()
                    }

                    // Content overlay
                    VStack(alignment: .leading, spacing: 20 * scale) {
                        if let gap = layout.textTopGap {
                            Color.clear.frame(height: gap * scale)
                        } else {
                            Spacer()
                        }

                        // Channel slides say which channel before they say what
                        // is on: the programme is still the headline, because
                        // that is what a viewer is choosing between, but without
                        // this the slide is indistinguishable from a library one.
                        if let stamp = currentSlide.channel {
                            channelEyebrow(stamp)
                        }

                        // Title
                        Text(displayTitle)
                            .font(.system(size: 64 * scale, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.8), radius: 10 * scale, x: 0, y: 4 * scale)

                        // Episode info for TV shows, video title for YouTube
                        if currentItem.type == .episode {
                            if isYouTubeContent || currentItem.hasDatedEpisodeNumbers {
                                // YouTube: show video title
                                Text(currentItem.name)
                                    .font(.system(size: 28 * scale, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .shadow(color: .black.opacity(0.6), radius: 4 * scale, x: 0, y: 2 * scale)
                                    .lineLimit(2)
                            } else {
                                // Regular TV: show S:E info
                                Text(formatEpisodeInfo(currentItem))
                                    .font(.system(size: 28 * scale, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .shadow(color: .black.opacity(0.6), radius: 4 * scale, x: 0, y: 2 * scale)
                            }
                        }

                        // Metadata row
                        HStack(spacing: 20 * scale) {
                            if let rating = currentItem.communityRating {
                                HStack(spacing: 8 * scale) {
                                    Image("TMDBLogo", label: Text("TMDb rating"))
                                        .resizable().scaledToFit()
                                        .frame(height: 24 * scale)
                                    Text(String(format: "%.1f", rating))
                                        .fontWeight(.semibold)
                                }
                            }

                            if let criticRating = currentItem.criticRating {
                                HStack(spacing: 6 * scale) {
                                    Text("🍅")
                                    Text("\(criticRating)%")
                                        .fontWeight(.semibold)
                                }
                            }

                            if isYouTubeContent {
                                // Show full date for YouTube
                                if let dateStr = DateFormatting.formatDate(currentItem.premiereDate) {
                                    Text(dateStr)
                                }
                                HStack(spacing: 6 * scale) {
                                    Image(systemName: "play.rectangle.fill")
                                    Text("YouTube")
                                }
                                .foregroundStyle(.red)
                            } else {
                                if let year = currentItem.productionYear {
                                    Text(String(year))
                                }

                                if let runtime = DateFormatting.formatRuntime(currentItem.runTimeTicks) {
                                    Text(runtime)
                                }
                            }

                            // Driven off a clock rather than the fetch, so it
                            // counts down between refreshes instead of sitting
                            // at whatever it said when the slide appeared.
                            if let stamp = currentSlide.channel {
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    if let remaining = stamp.timeRemaining(at: context.date) {
                                        Text(remaining)
                                            .foregroundStyle(layout.accent)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                        .font(.system(size: 24 * scale, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))

                        // Description
                        if let overview = currentItem.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.system(size: 22 * scale))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(3)
                                .frame(maxWidth: 800 * scale, alignment: .leading)
                                .padding(.top, 4 * scale)
                        }

                        Spacer()
                    }
                    // Wider margin than the rows below (which sit at 40 against
                    // the rail): this is 64pt display type, and tightening it to
                    // match the poster rows pushed the block uncomfortably far
                    // left. Large type needs the extra breathing room.
                    .padding(.horizontal, 80 * scale)
                    // Centre the text in the hero's *solid* area, not its full
                    // height. The bottom 10% is masked to transparent (and the
                    // first row overlaps it), so centring on the raw height puts
                    // the block visibly low. Reserving the faded band lifts it
                    // to the optical centre.
                    .padding(.bottom, geometry.size.height * 0.1)
                    // iPad only: the hero runs up behind the status bar and the
                    // header strip, so centre the text in what is left visible.
                    .padding(.top, layout.topInset)
                }
            }
            .heroFrame(layout)
            // Non-interactive ambient wallpaper: full-bleed (edge to edge), not a
            // card — no focus, no border, no scale (focus skips it to the first
            // row). Fade only the bottom edge to transparent so the hero dissolves
            // into the page background instead of ending on a hard horizontal seam
            // (its fill is lighter than the page gradient lower down). Fade starts
            // at 0.9 so the title/metadata above it stay fully opaque.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.0),
                        .init(color: .white, location: 0.9),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityDescription)
        // Coming back (a detail page popped) picks the slide up where it
        // left off rather than giving it a fresh interval: it used to stay
        // up for as long as 12 s (#1062).
        .onAppear {
            isOnScreen = true
            startAutoAdvance()
        }
        .onDisappear {
            isOnScreen = false
            slideClock.pause(at: Date())
            stopAutoAdvance()
        }
        // Time in the background is not time on screen: the clock stops with
        // the app and the slide resumes where it was when the app returns.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                startAutoAdvance()
            } else {
                slideClock.pause(at: Date())
                stopAutoAdvance()
            }
        }
        // Any move to another slide, the timer's or a swipe, gives that slide
        // its own full interval.
        .onChange(of: currentIndex) { _, _ in restartAutoAdvance() }
        .onChange(of: isPaused) { _, paused in
            if paused {
                stopAutoAdvance()
            } else {
                restartAutoAdvance()
            }
        }
        .onChange(of: reduceMotion) { _, _ in restartAutoAdvance() }
        .onChange(of: voiceOverOn) { _, _ in restartAutoAdvance() }
        // The timer's closure captured `slides` when it was scheduled: a hero
        // that first showed one slide never rotated once a refresh added more,
        // and a shrink kept the old count as its modulus.
        .onChange(of: slides.count) { _, _ in restartAutoAdvance() }
    }

    /// LIVE, then the station the way every other channel label reads:
    /// logo, then name.
    private func channelEyebrow(_ stamp: HeroSlide.Stamp) -> some View {
        HStack(spacing: 14 * scale) {
            HStack(spacing: 8 * scale) {
                Circle().fill(Color.red).frame(width: 10 * scale, height: 10 * scale)
                Text("LIVE")
                    .font(.system(size: 18 * scale, weight: .bold))
                    .tracking(1.2 * scale)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14 * scale)
            .padding(.vertical, 7 * scale)
            .background(Capsule().fill(.black.opacity(0.55)))

            HStack(spacing: 10 * scale) {
                if stamp.logo != nil {
                    ChannelLogoView(channelId: stamp.id, logo: stamp.logo, mono: true, size: 26 * scale)
                }
                Text(stamp.name.uppercased())
            }
            .font(.system(size: 20 * scale, weight: .heavy))
            .tracking(1.4 * scale)
            .foregroundStyle(.white)
            .padding(.horizontal, 16 * scale)
            .padding(.vertical, 7 * scale)
            .background(Capsule().fill(.black.opacity(0.55)))
            .overlay(Capsule().stroke(.white.opacity(0.3), lineWidth: 1))
        }
        .shadow(color: .black.opacity(0.6), radius: 6 * scale, x: 0, y: 2 * scale)
    }

    /// Whether the hero rotates by itself (#943). Not under Reduce Motion, and
    /// not under VoiceOver: the hero is one element, so its label used to
    /// change under the cursor every few seconds. Swiping still moves it.
    static func autoAdvances(slideCount: Int, isPaused: Bool, reduceMotion: Bool, voiceOver: Bool) -> Bool {
        slideCount > 1 && !isPaused && !reduceMotion && !voiceOver
    }

    private func formatEpisodeInfo(_ item: BaseItemDto) -> String {
        if item.hasDatedEpisodeNumbers { return item.name }
        let season = item.parentIndexNumber ?? 1
        let episode = item.indexNumber ?? 1
        return "S\(season) E\(episode) • \(item.name)"
    }
}

// MARK: - Backdrop

extension HeroSection {
    /// The slide's backdrop: local artwork when the caller has it, otherwise
    /// the server's, by the same fallback chain as always.
    @ViewBuilder
    private func heroImage(maxWidth: Int) -> some View {
        if let local = localBackdrop?(currentItem) {
            local
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            SmartPosterImage(
                itemIds: heroFallbackIds,
                // Sized to the picture actually drawn, never a flat 4K:
                // Jellyfin treats maxWidth as a cap, so a 3840 request
                // on tvOS (whose slot draws ~850pt) was a 33 MB decode
                // downsampled on sight, every 6-second rotation.
                maxWidth: maxWidth,
                imageTypes: heroImageTypes,
                contentMode: .fit,
                serverID: serverID,
                tagSource: currentItem
            )
        }
    }
}

// MARK: - Layout

/// What differs between the tvOS hero and the iPad one. The composition —
/// gradients, masks, text block, rotation — is one shared view; only the
/// sizes and the frame change.
struct HeroLayout {
    /// Multiplier for every fixed size (type, spacing, padding). 1 on tvOS.
    var scale: CGFloat = 1
    /// The hero's height. nil keeps the tvOS frame: 32:9 of its width.
    var height: CGFloat?
    /// Height of the chrome drawn over the hero's top edge (status bar and
    /// header on iPad), which the text block is centred below.
    var topInset: CGFloat = 0
    /// Let the backdrop box grow past 70% of the width when that is what a
    /// 16:9 backdrop needs to fill the hero's height (an iPad in portrait).
    /// Off on tvOS, whose 32:9 frame never needs it.
    var widensImageToFillHeight = false
    /// Feather the picture's top edge (#787): the iPad picture sits under the
    /// status bar and header, where a hard top line showed. Off on tvOS, whose
    /// picture is flush to the screen's top: a feather there drew a dark strip.
    var fadesImageTop = true
    /// Pin the text block this far (before scaling) below `topInset` instead
    /// of centring it. tvOS centres it in a short 32:9 frame, which lands it
    /// near the top; a taller iPad hero centres it visibly low, so the iPad
    /// places it where the TV's ends up. nil centres (tvOS).
    var textTopGap: CGFloat?
    /// The countdown colour on a channel slide (each target's theme accent).
    var accent: Color

    func imageWidth(in size: CGSize) -> CGFloat {
        let base = size.width * 0.7
        guard widensImageToFillHeight else { return base }
        return min(size.width, max(base, size.height * 16 / 9))
    }

    /// Points a 16:9 backdrop actually occupies: it is drawn `.fit` in a
    /// box `imageWidth` wide and as tall as the hero.
    func displayedImagePoints(in size: CGSize) -> CGFloat {
        return min(imageWidth(in: size), size.height * 16 / 9)
    }

    /// The pixel width to request for the backdrop.
    @MainActor
    func imagePixelWidth(in size: CGSize) -> Int {
        let points = displayedImagePoints(in: size)
        // Before layout settles the proposal can be zero; don't cache a
        // 40px placeholder request for it.
        guard points >= 1 else { return 1920 }
        return ImageSizing.pixelWidth(points: points)
    }
}

private extension View {
    @ViewBuilder
    func heroFrame(_ layout: HeroLayout) -> some View {
        if let height = layout.height {
            frame(height: height)
        } else {
            aspectRatio(32/9, contentMode: .fit)
        }
    }
}

// MARK: - Auto-advance

extension HeroSection {
    private func startAutoAdvance() {
        guard isOnScreen, scenePhase == .active else { return }
        guard Self.autoAdvances(slideCount: slides.count, isPaused: isPaused,
                                reduceMotion: reduceMotion, voiceOver: voiceOverOn) else { return }
        // A second onAppear without an intervening onDisappear (tab switch,
        // navigation pop) would otherwise orphan the previous timer, which
        // keeps mutating currentIndex — the hero then advances at a multiple
        // of the intended rate and never settles.
        autoAdvanceTimer?.invalidate()
        let now = Date()
        let firstTick = now.addingTimeInterval(slideClock.resume(at: now, slideDuration: slideDuration))
        // One tick per slide advances the hero; the first comes when the
        // slide on screen has had its full interval.
        let timer = Timer(fire: firstTick, interval: slideDuration, repeats: true) { timer in
            // Added to the main run loop below, so this runs on the main
            // thread; a tick already queued when the timer was invalidated
            // (the hero left, or a restart replaced it) does nothing.
            MainActor.assumeIsolated {
                guard timer.isValid, autoAdvanceTimer === timer else { return }
                slideClock.slideStarted(at: Date())
                withAnimation(.easeInOut(duration: 0.6)) {
                    currentIndex = (currentIndex + 1) % slides.count
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoAdvanceTimer = timer
    }

    /// Starts the slide on screen over with a full interval.
    private func restartAutoAdvance() {
        stopAutoAdvance()
        slideClock = HeroSlideClock()
        startAutoAdvance()
    }

    private func stopAutoAdvance() {
        autoAdvanceTimer?.invalidate()
        autoAdvanceTimer = nil
    }
}

/// How long the hero's current slide has been on screen, across the hero
/// leaving and coming back (a detail page pushed over Home and popped).
/// Time away does not count; time shown before leaving does.
struct HeroSlideClock: Equatable {
    /// Seconds shown before the hero last went away.
    private(set) var shownBefore: TimeInterval = 0
    /// When the hero last came on screen, while it is on screen.
    private(set) var shownSince: Date?

    /// The hero is on screen again: returns how long until its slide is due
    /// to advance, never less than zero.
    mutating func resume(at now: Date, slideDuration: TimeInterval) -> TimeInterval {
        // A second appear with no disappear between keeps what it had shown.
        pause(at: now)
        shownSince = now
        return max(0, slideDuration - shownBefore)
    }

    /// The hero went away: bank the time the slide was shown.
    mutating func pause(at now: Date) {
        if let since = shownSince {
            shownBefore += max(0, now.timeIntervalSince(since))
        }
        shownSince = nil
    }

    /// The hero moved on to a new slide.
    mutating func slideStarted(at now: Date) {
        shownBefore = 0
        shownSince = now
    }
}
