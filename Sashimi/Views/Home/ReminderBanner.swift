import SwiftUI

/// Hosts SashimiTV reminders at the app's root: ticks the clock, shows the
/// banner when one is due, and tunes in on Play/Pause.
private struct StationReminderHost: ViewModifier {
    /// How long an ignored banner stays up.
    private static let bannerSeconds: UInt64 = 45

    @ObservedObject private var reminders = StationReminders.shared
    @State private var tuned: TunedChannel?
    @StateObject private var tuner = ChannelTuner()
    private let clock = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    /// SashimiTV reminders are for a Jellyfin server's channels: on Plex a
    /// reminder set earlier neither shows nor tunes.
    private var channelsAllowed: Bool { SessionManager.shared.activeCapabilities.channels }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                // Deliberately not focusable — a banner that took focus would
                // pull it out of wherever the viewer is, the exact class of bug
                // the rail had. Play/Pause answers it instead.
                if channelsAllowed, let due = reminders.due {
                    ReminderBanner(reminder: due)
                        .padding(.top, 40)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .motion(.easeInOut(duration: 0.35), value: reminders.due)
            // Ignored, it clears itself; the reminder is still in the list
            // until its programme ends.
            .task(id: reminders.due?.id) {
                guard let id = reminders.due?.id else { return }
                try? await Task.sleep(nanoseconds: Self.bannerSeconds * NSEC_PER_SEC)
                guard !Task.isCancelled, reminders.due?.id == id else { return }
                reminders.dismiss()
            }
            .onReceive(clock) { _ in reminders.tick() }
            .onAppear { reminders.tick() }
            .onPlayPauseCommand {
                guard channelsAllowed, let due = reminders.due else { return }
                Task {
                    // The banner stays up until the channel is actually tuned,
                    // so a failed tune can be retried with another press.
                    let outcome = await tuner.tune(
                        channelID: due.channelID,
                        resolve: { await GuideViewModel().tuneIn(to: due.channelID) },
                        item: { try await JellyfinClient.shared.getItem(itemId: $0) }
                    )
                    switch outcome {
                    case .tuned(let result):
                        reminders.dismiss()
                        tuned = result
                    case .offAir, .failed:
                        ToastManager.shared.show(ChannelTuner.failureMessage(channelName: due.channelName))
                    case .busy:
                        break
                    }
                }
            }
            .fullScreenCover(item: $tuned) { tuned in
                PlayerView(item: tuned.item, channelContext: tuned.context)
            }
    }
}

extension View {
    func stationReminders() -> some View { modifier(StationReminderHost()) }
}

/// "Survivor starts in 5 min on Unscripted — press ⏯ to watch."
struct ReminderBanner: View {
    let reminder: StationReminders.Reminder

    /// `String(localized:)` rather than a literal in a ternary: that infers
    /// `String` and skips the String Catalog.
    static func statusText(minutes: Int, channelName: String, bundle: Bundle = .main) -> String {
        minutes > 0
            ? String(localized: "Starts in \(minutes) min on \(channelName)", bundle: bundle)
            : String(localized: "On now on \(channelName)", bundle: bundle)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let now = StationReminders.shared.time(at: context.date)
            let minutes = Int((reminder.startsAt.timeIntervalSince(now) / 60).rounded(.up))
            HStack(spacing: 18) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(SashimiTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(reminder.title)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                    Text(Self.statusText(minutes: minutes, channelName: reminder.channelName))
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 24)
                Label("Watch", systemImage: "playpause.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(SashimiTheme.accentForeground)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(SashimiTheme.accent))
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(width: 1100)
            .background(
                RoundedRectangle(cornerRadius: 22)
                    .fill(.black.opacity(0.85))
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.1), lineWidth: 1))
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SpokenText.reminder(reminder, now: now))
        }
        // It takes no focus, so how to answer it is said too (#943).
        .announcesReminder(reminder) {
            SpokenText.joined([
                SpokenText.reminder(reminder, now: StationReminders.shared.time(at: Date())),
                String(localized: "Press Play/Pause to watch.")
            ])
        }
    }
}
