import SwiftUI

/// The Downloads screen's line when the downloads list didn't open normally
/// this launch (`DownloadStoreLoader.Recovery`); nothing otherwise.
struct DownloadStoreNotice: View {
    let recovery: DownloadStoreLoader.Recovery

    var body: some View {
        if let notice = DownloadStoreLoader.notice(for: recovery) {
            Label(notice, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(MobileColors.warning)
                .padding()
        }
    }
}
