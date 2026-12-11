import Foundation
import MiQatCore
import Testing
@testable import MiQatCrypto

@Suite struct InviteTests {
    let identity = try! Identity(seed: .generate())
    let device = DeviceKey()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func linkRoundTrip() throws {
        let endpoint = Endpoint(host: "2001:db8::1", port: 50123, kind: .ipv6)
        let invite = try Invite.create(identity: identity, device: device, displayName: "Davide",
                                       endpoints: [endpoint], now: now)
        #expect(invite.link.hasPrefix("miqat://invite/"))

        let parsed = try Invite.parse(invite.link, now: now)
        #expect(parsed.payload == invite.payload)
        #expect(parsed.contact.id == identity.publicKey)
        #expect(parsed.contact.displayName == "Davide")
        #expect(parsed.contact.endpoints == [endpoint])
        #expect(parsed.contact.deviceKeys == [device.agreementKey.publicKey.rawRepresentation])
    }

    @Test func linkFitsInAQRCode() throws {
        let invite = try Invite.create(identity: identity, device: device, displayName: "A fairly long display name",
                                       endpoints: [Endpoint(host: "203.0.113.7", port: 50123, kind: .ipv4Mapped)],
                                       now: now)
        // A version 25 QR code at error correction M holds about 1,000 bytes.
        #expect(invite.link.utf8.count < 1_000)
    }

    @Test func rejectsTamperedPayload() throws {
        let invite = try Invite.create(identity: identity, device: device, displayName: "Davide", now: now)
        let other = try Invite.create(identity: Identity(seed: .generate()), device: device,
                                      displayName: "Mallory", now: now)
        // Mallory's payload with Davide's signature.
        let payload = other.link.dropFirst("miqat://invite/".count).split(separator: ".")[0]
        let signature = invite.link.split(separator: ".").last!
        #expect(throws: InviteError.badSignature) { try Invite.parse("\(payload).\(signature)", now: now) }
    }

    @Test func rejectsForeignDeviceKey() throws {
        // Device certificate signed by someone else: the identity signature is valid,
        // but the device was not certified by this identity.
        let stranger = try Identity(seed: .generate())
        let payload = InvitePayload(
            version: 1,
            identityKey: identity.publicKey.rawValue,
            deviceKey: device.agreementKey.publicKey.rawRepresentation,
            deviceCertificate: try device.certificate(signedBy: stranger),
            displayName: "Davide", endpoints: [], expiresAt: now.addingTimeInterval(60), nonce: Data(count: 16)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        let bytes = try encoder.encode(payload)
        let signature = try identity.signingKey.signature(for: bytes)
        let text = bytes.base64URLEncoded + "." + signature.base64URLEncoded
        #expect(throws: InviteError.badDeviceCertificate) { try Invite.parse(text, now: now) }
    }

    @Test func rejectsExpired() throws {
        let invite = try Invite.create(identity: identity, device: device, displayName: "Davide",
                                       lifetime: 60, now: now)
        #expect(throws: InviteError.expired) { try Invite.parse(invite.link, now: now.addingTimeInterval(61)) }
    }

    @Test func rejectsGarbage() {
        #expect(throws: InviteError.malformed) { try Invite.parse("miqat://invite/not-an-invite") }
        #expect(throws: InviteError.malformed) { try Invite.parse("") }
    }
}
