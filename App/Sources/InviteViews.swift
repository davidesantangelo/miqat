import CoreImage.CIFilterBuiltins
import MiQatCrypto
import SwiftUI

struct InviteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var invite: Invite?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 20) {
            Text("Invite someone").font(.title2.bold())
            if let invite {
                QRCodeView(text: invite.link)
                    .frame(width: 220, height: 220)
                Text("Let them scan this code, or send them the link. It expires in 7 days and contains your current address, so share it only with people you trust.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                Button(copied ? "Copied" : "Copy invite link", systemImage: copied ? "checkmark" : "link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(invite.link, forType: .string)
                    copied = true
                }
                .buttonStyle(.borderedProminent)
                if let account = model.account {
                    VStack(spacing: 4) {
                        Text("Your fingerprint").font(.caption).foregroundStyle(.secondary)
                        Text(account.identity.fingerprint)
                            .font(.caption.monospaced())
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                    }
                }
            } else {
                ProgressView()
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 420)
        .task { invite = try? await model.makeInvite() }
    }
}

struct AddContactSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a contact").font(.title2.bold())
            if let invite = model.pendingInvite {
                Text("Add **\(invite.payload.displayName)** to your contacts?")
                Text("Compare this fingerprint with theirs to be sure nobody is in between:")
                    .foregroundStyle(.secondary).font(.callout)
                Text(Fingerprint.format(invite.contact.id))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                HStack {
                    Button("Cancel") { model.pendingInvite = nil; dismiss() }
                    Spacer()
                    Button("Add contact") {
                        Task {
                            await model.acceptPendingInvite()
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Paste the invite link you received.").foregroundStyle(.secondary)
                TextField("miqat://invite/…", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.open(inviteText: text) }
                if let error = model.inviteError {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                HStack {
                    Button("Cancel") { model.inviteError = nil; dismiss() }
                    Spacer()
                    Button("Continue") { model.open(inviteText: text) }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.isEmpty)
                }
            }
        }
        .padding(28)
        .frame(width: 460)
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.render(text) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(.white, in: .rect(cornerRadius: 12))
        }
    }

    static func render(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
