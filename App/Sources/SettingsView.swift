import MiQatNet
import SwiftUI

/// Shows the engine's last network observations without initiating any new connections.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Network diagnostics").font(.title2.weight(.semibold))
            if let result = model.reachability {
                HStack(spacing: 7) {
                    Circle().fill(result.reachableFromInternet ? Color.green : .orange)
                        .frame(width: 7, height: 7)
                    Text(status(result)).fontWeight(.medium)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.listeningPort == nil ? "Waiting for listener…" : "Checking router…")
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(spacing: 12) {
                row("Listening port", model.listeningPort.map(String.init) ?? "—")
                if let result = model.reachability {
                    if let endpoint = result.publicEndpoint {
                        row("Public address", "\(endpoint.host):\(endpoint.port)")
                    }
                    row("Port mapping", result.publicEndpoint == nil ? "None" : result.method?.rawValue ?? "—")
                    row("Global IPv6", result.hasGlobalIPv6 ? "Available" : "Unavailable")
                }
            }
        }
        .padding(24)
        .frame(width: 380)
    }

    private func status(_ result: Reachability) -> String {
        if result.publicEndpoint != nil { return "Public IPv4 port mapped" }
        if result.hasGlobalIPv6 { return "IPv6 available" }
        return result.behindCarrierNAT ? "Shared IPv4 address (CGNAT)" : "No public port detected"
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}
