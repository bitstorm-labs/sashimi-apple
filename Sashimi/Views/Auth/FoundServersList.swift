import SwiftUI

/// The servers found on the network, to pick one from.
struct FoundServersList: View {
    let servers: [ServerDiscovery.DiscoveredServer]
    /// To tell a server found from these when they have the same name.
    let saved: [ServerConfig]
    let pick: (ServerDiscovery.DiscoveredServer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(servers) { server in
                Button {
                    pick(server)
                } label: {
                    HStack {
                        Image(systemName: "server.rack")
                            .font(.callout)
                            .foregroundStyle(SashimiTheme.accent)
                        VStack(alignment: .leading) {
                            Text(server.name)
                                .foregroundStyle(SashimiTheme.textPrimary)
                                .lineLimit(1)
                            Text(verbatim: server.id)
                                .font(.caption)
                                .foregroundStyle(SashimiTheme.textTertiary)
                            ForEach(server.notes(found: servers, saved: saved), id: \.self) { note in
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(SashimiTheme.textSecondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(SashimiTheme.textTertiary)
                    }
                    .padding()
                    .background(SashimiTheme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
