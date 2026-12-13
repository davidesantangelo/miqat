import MiQatNet
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Binding var appearance: AppAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Appearance").font(.headline)
                Spacer()
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag(AppAppearance.system)
                    Text("Light").tag(AppAppearance.light)
                    Text("Dark").tag(AppAppearance.dark)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 214)
            }
            Divider()
            Text("Network diagnostics").font(.headline)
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
