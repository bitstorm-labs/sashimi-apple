import SwiftUI

/// DownloadManager's toast ("Downloading 6 episodes...", "Will download on
/// Wi-Fi"), shown at the top for three seconds. Tapping it opens Downloads.
struct DownloadToastModifier: ViewModifier {
    @ObservedObject private var downloadManager = DownloadManager.shared
    let onTap: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message = downloadManager.toastMessage {
                    Button {
                        onTap()
                        downloadManager.toastMessage = nil
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text(message)
                                .font(MobileTypography.body)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    // Per message, like ContinueWatchingRemovalToast: an
                    // .onAppear timer was armed once per view, so a second
                    // toast was cleared early by the first one's timer.
                    .task(id: downloadManager.toastID) {
                        try? await Task.sleep(for: Announcement.visibleFor(DownloadToastTiming.visibleFor))
                        guard !Task.isCancelled else { return }
                        withAnimation {
                            DownloadToastTiming.dismiss(message, from: &downloadManager.toastMessage)
                        }
                    }
                }
            }
            .animation(.easeInOut, value: downloadManager.toastMessage)
            .onChange(of: downloadManager.toastID, initial: true) {
                if let message = downloadManager.toastMessage { Announcement.post(message) }
            }
    }
}

/// When a toast goes away: three seconds after it appeared, and only if it
/// is still the one showing.
enum DownloadToastTiming {
    static let visibleFor: Duration = .seconds(3)

    static func dismiss(_ message: String, from current: inout String?) {
        if current == message { current = nil }
    }
}

extension View {
    func downloadToast(onTap: @escaping () -> Void) -> some View {
        modifier(DownloadToastModifier(onTap: onTap))
    }
}
