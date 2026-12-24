import Foundation

@MainActor
final class PlaybackSessionReporter: PlayerPlaybackReporting {
    private let serverID: String?
    private let userID: String?
    private let client: any PlaybackReportingClient
    private let delivery: PlaybackReportDelivery
    private var hasStarted = false
    private var stopRequested = false
    private var completionRequested = false
    private var pendingStoppedReport: PendingPlaybackReport?
    private(set) var lastStoppedReportEndedSession = false

    init(
        serverID: String?,
        userID: String? = nil,
        client: any PlaybackReportingClient,
        delivery: PlaybackReportDelivery? = nil
    ) {
        self.serverID = serverID
        self.userID = userID
        self.client = client
        self.delivery = delivery ?? PlaybackReportDelivery.shared
    }

    func reset() {
        hasStarted = false
        stopRequested = false
        completionRequested = false
        pendingStoppedReport = nil
        lastStoppedReportEndedSession = false
    }

    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        stopRequested = true
        let report = report(
            itemID: itemID,
            positionTicks: positionTicks,
            playSessionID: playSessionID,
            kind: .stopped
        )
        pendingStoppedReport = delivery.enqueue(report)
    }

    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {
        guard !hasStarted else { return }
        hasStarted = true
        await delivery.sendStart(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .start),
            playMethod: playMethod,
            client: client
        )
    }

    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        await delivery.sendProgress(
            report(
                itemID: itemID,
                positionTicks: positionTicks,
                playSessionID: playSessionID,
                kind: .progress,
                isPaused: isPaused
            ),
            client: client
        )
    }

    func endSession(itemID: String, positionTicks: Int64, playSessionID: String) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        await delivery.sendStopped(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .stopped),
            client: client
        )
    }

    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        lastStoppedReportEndedSession = false
        if let pendingStoppedReport {
            self.pendingStoppedReport = nil
            let delivered = await delivery.sendStopped(pendingStoppedReport, client: client)
            lastStoppedReportEndedSession = delivered && pendingStoppedReport.playSessionID != nil
            return
        }
        guard hasStarted, !stopRequested, !completionRequested else { return }
        stopRequested = true
        let delivered = await delivery.sendStopped(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .stopped),
            client: client
        )
        lastStoppedReportEndedSession = delivered && playSessionID != nil
    }

    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        completionRequested = true
        await delivery.sendCompletion(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .completion),
            client: client
        )
    }

    private func report(
        itemID: String,
        positionTicks: Int64,
        playSessionID: String?,
        kind: PlaybackReportKind,
        playMethod: String? = nil,
        isPaused: Bool = false
    ) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: serverID ?? "",
            userID: userID,
            itemID: itemID,
            playSessionID: playSessionID,
            kind: kind,
            playMethod: playMethod,
            positionTicks: positionTicks,
            isPaused: isPaused
        )
    }
}
