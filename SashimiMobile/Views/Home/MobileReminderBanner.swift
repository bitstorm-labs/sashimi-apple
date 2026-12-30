import SwiftUI

/// Hosts SashimiTV reminders at the iPad/iPhone root: ticks the clock and shows
/// a banner with a Watch button when one is due. The system notification is
/// scheduled separately by StationReminders, for when the app is closed.
private struct MobileStationReminderHost: ViewModifier {
    @ObservedObject private var reminders = StationReminders.shared
    @State private var tuned: TunedChannel?
    @StateObject private var tuner = ChannelTuner()
    @State private var tuning: Task<Void, Never>?
    @State private var tuneFailure: ChannelTuneFailure?
    @ObservedObject private var session = SessionManager.shared
    /// SashimiTV is a Jellyfin plugin: no reminders over a Plex server.
    private var channelsAllowed: Bool { session.activeCapabilities.channels }
    private let clock = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                // The message goes under the banner, which stays up to try again.
                VStack(spacing: MobileSpacing.xs) {
                    if channelsAllowed, let due = reminders.due {
                        MobileReminderBanner(
                            reminder: due,
                            isTuning: tuner.tuningChannelID != nil,
                            onWatch: { watch(due) },
                            onDismiss: {
                                tuning?.cancel()
                                reminders.dismiss()
                            }
                        )
                        .padding(.horizontal, 16)
                        // Before the page it lies over (#943).
                        .accessibilityElement(children: .contain)
                        .accessibilitySortPriority(1)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    ChannelTuneFailureToast(failure: $tuneFailure)
                }
                .padding(.top, 8)
            }
            .motion(.easeInOut(duration: 0.3), value: reminders.due)
            .onReceive(clock) { _ in reminders.tick() }
            .onAppear { reminders.tick() }
            .fullScreenCover(item: $tuned) { tuned in
                MobilePlayerView(item: tuned.item, channelContext: tuned.context)
            }
    }

    private func watch(_ reminder: StationReminders.Reminder) {
        tuning = Task {
            let outcome = await tuner.tune(to: reminder.channelID)
            // Dismissed while the server was being asked.
            guard !Task.isCancelled else { return }
            switch outcome {
            case .tuned(let result):
                reminders.dismiss()
                tuned = result
            case .offAir, .failed:
                tuneFailure = ChannelTuneFailure(channelName: reminder.channelName)
            case .busy:
                break
            }
        }
    }
}

extension View {
    func mobileStationReminders() -> some View { modifier(MobileStationReminderHost()) }
}

struct MobileReminderBanner: View {
    let reminder: StationReminders.Reminder
    /// The channel is being opened: Watch waits for that.
    var isTuning = false
    let onWatch: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let now = StationReminders.shared.time(at: context.date)
            let minutes = Int((reminder.startsAt.timeIntervalSince(now) / 60).rounded(.up))
            ReadingRow(spacing: 12) {
                Image(systemName: "bell.fill").foregroundStyle(MobileColors.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(reminder.title).font(.headline).foregroundStyle(.white)
                    Text(minutes > 0 ? LocalizedStringKey("Starts in \(minutes) min on \(reminder.channelName)") : LocalizedStringKey("On now on \(reminder.channelName)"))
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SpokenText.reminder(reminder, now: now))
                HStack(spacing: 12) {
                    Button(action: onWatch) {
                        Text("Watch").foregroundStyle(MobileColors.onAccent)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(MobileColors.accent)
                    .disabled(isTuning)
                    Button(action: onDismiss) {
                        Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("Dismiss reminder")
                }
            }
            .padding(14)
            .frame(maxWidth: 640)
            .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.95)))
        }
        .announcesReminder(reminder) {
            SpokenText.reminder(reminder, now: StationReminders.shared.time(at: Date()))
        }
    }
}

/// Every reminder on this device; swipe to clear one, or clear them all.
struct MobileRemindersList: View {
    @ObservedObject private var reminders = StationReminders.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(reminders.reminders.sorted { $0.startsAt < $1.startsAt }) { reminder in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reminder.title).font(.headline)
                        Text("\(ClockTime.weekdayTime(reminder.startsAt, wide: true)) · \(reminder.channelName)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SpokenText.reminderRow(reminder))
                    .swipeActions {
                        Button(role: .destructive) { reminders.remove(reminder) } label: { Label("Clear", systemImage: "bell.slash") }
                    }
                }
            }
            .overlay {
                if reminders.reminders.isEmpty {
                    ContentUnavailableView("No reminders", systemImage: "bell",
                                           description: Text("Long-press a programme in the guide to set one."))
                }
            }
            .navigationTitle("Reminders")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Clear All", role: .destructive) { reminders.clearAll() }
                        .disabled(reminders.reminders.isEmpty)
                }
            }
        }
        .readingTextSize()
    }
}
