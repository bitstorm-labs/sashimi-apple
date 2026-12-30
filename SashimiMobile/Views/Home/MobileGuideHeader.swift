import SwiftUI

/// The guide's title, its buttons and the date. The date goes under the title
/// where the line has no room for it, in a narrow window or with large text.
struct MobileGuideHeader: View {
    @Binding var showReminders: Bool
    @Binding var showManageChannels: Bool
    @ObservedObject private var reminders = StationReminders.shared
    @ObservedObject private var session = SessionManager.shared

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                title
                Spacer()
                buttons
                date
            }
            VStack(alignment: .leading, spacing: MobileSpacing.xxs) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer()
                    buttons
                }
                date
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, MobileSpacing.md)
        .padding(.top, MobileSpacing.md)
        .padding(.bottom, MobileSpacing.sm)
    }

    private var title: some View {
        Text("Guide")
            .font(.largeTitle.bold())
            .foregroundStyle(MobileColors.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var buttons: some View {
        if !reminders.reminders.isEmpty {
            Button { showReminders = true } label: {
                Label("\(reminders.reminders.count)", systemImage: "bell.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(MobileColors.accentText)
            .accessibilityLabel(SpokenText.joined([String(localized: "Reminders"), String(reminders.reminders.count)]))
        }
        if session.canManageChannels(serverID: nil) {
            Button { showManageChannels = true } label: {
                Label("Manage", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(MobileColors.accentText)
            .accessibilityLabel("Manage Channels")
        }
    }

    private var date: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(ClockTime.dateTime(context.date))
                .font(.subheadline)
                .foregroundStyle(MobileColors.textSecondary)
        }
    }
}
