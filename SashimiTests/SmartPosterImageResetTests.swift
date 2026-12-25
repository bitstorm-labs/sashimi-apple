import Network
import SwiftUI
import XCTest
@testable import Sashimi

/// A poster view reused for another item (a recycled grid cell, a refreshed
/// row) starts its fallback walk over (#1070), in the real view.
@MainActor
final class SmartPosterImageResetTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var itemIds: [String]
        init(_ itemIds: [String]) { self.itemIds = itemIds }
    }

    private struct Host: View {
        @ObservedObject var model: Model
        let server: URL
        var body: some View {
            SmartPosterImage(itemIds: model.itemIds, maxWidth: 200, imageTypes: ["Primary"], serverURL: server)
        }
    }

    func testAReusedViewAsksForTheNewItemsFirstImage() async throws {
        let server = try await NotFoundServer.start()
        defer { server.stop() }
        let model = Model(["old-a", "old-b"])
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = UIHostingController(
            rootView: Host(model: model, server: try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)")))
        )
        window.makeKeyAndVisible()
        defer { window.rootViewController = nil; window.isHidden = true }

        // The old item has no picture of its own: the walk is on its second id.
        try await wait(for: "/Items/old-b/Images/Primary", at: server)
        model.itemIds = ["new-a", "new-b"]

        try await wait(for: "/Items/new-a/Images/Primary", at: server)
    }

    private func wait(for path: String, at server: NotFoundServer, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 where !server.paths.contains(path) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(server.paths.contains(path), "asked for \(server.paths)", file: file, line: line)
    }
}

/// A localhost server that has no pictures and notes which were asked for.
/// (The image pipeline's session takes no `URLProtocol` stubs.)
private final class NotFoundServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "NotFoundServer")
    private let lock = NSLock()
    private var asked: [String] = []

    var paths: [String] { lock.withLock { asked } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> NotFoundServer {
        let server = try NotFoundServer()
        server.listener.newConnectionHandler = { [weak server] in server?.answer($0) }
        server.listener.start(queue: server.queue)
        for _ in 0..<500 where server.listener.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        return server
    }

    func stop() { listener.cancel() }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, _, _ in
            let target = String(bytes: data ?? Data(), encoding: .utf8)?.split(separator: " ").dropFirst().first ?? ""
            lock.withLock { asked.append(String(target.prefix { $0 != "?" })) }
            let response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
