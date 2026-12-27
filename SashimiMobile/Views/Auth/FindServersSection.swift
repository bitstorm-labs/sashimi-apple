import SwiftUI

/// Under the address field: looks for Jellyfin servers on the network, once
/// asked to. Picking one only fills in the address.
struct FindServersSection: View {
    @ObservedObject var finder: LocalServerFinder
    let network: LocalNetwork
    /// To tell a server found from these when they have the same name.
    let saved: [ServerConfig]
    @Binding var serverURL: String

    var body: some View {
        Section {
            Button {
                finder.start(on: network)
            } label: {
                HStack {
                    Label("Find Servers on Network", systemImage: "antenna.radiowaves.left.and.right")
                    Spacer()
                    if finder.state == .searching { ProgressView() }
                }
            }
            .disabled(finder.state == .searching)

            ForEach(finder.servers) { server in
                row(server)
            }
        } footer: {
            if let message { Text(message) }
        }
    }

    private func row(_ server: ServerDiscovery.DiscoveredServer) -> some View {
        let address = server.url?.absoluteString ?? ""
        return Button {
            serverURL = address
        } label: {
            HStack {
                // A label like the button's, so that the texts line up.
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(verbatim: server.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(server.notes(found: finder.servers, saved: saved), id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "server.rack")
                        .foregroundStyle(.tint)
                }
                Spacer()
                if serverURL == address {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(serverURL == address ? .isSelected : [])
    }

    private var message: LocalizedStringKey? {
        switch finder.state {
        case .idle, .searching:
            nil
        case .finished:
            finder.servers.isEmpty ? "No servers found on your network. Type the server's address above." : nil
        case .notAllowed:
            "Sashimi isn't allowed on your local network. Allow it in Settings, or type the server's address above."
        case .noNetwork:
            "Sashimi can only look for servers on Wi-Fi or a wired network. Type the server's address above."
        }
    }
}
