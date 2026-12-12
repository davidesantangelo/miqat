import Foundation
import MiQatCore
import Testing
@testable import MiQatNet

@Suite struct NATPMPTests {
    @Test func mapRequestLayout() {
        let request = NATPMP.mapTCPRequest(internalPort: 50123, externalPort: 50123, lifetime: 3600)
        #expect([UInt8](request) == [0, 2, 0, 0, 0xc3, 0xcb, 0xc3, 0xcb, 0, 0, 0x0e, 0x10])
    }

    @Test func parsesExternalAddress() throws {
        let reply = Data([0, 128, 0, 0, 0, 0, 0, 1, 203, 0, 113, 7])
        #expect(try NATPMP.parseExternalAddress(reply) == "203.0.113.7")
        #expect(throws: NATPMP.Failure.resultCode(3)) {
            try NATPMP.parseExternalAddress(Data([0, 128, 0, 3, 0, 0, 0, 1, 0, 0, 0, 0]))
        }
    }

    @Test func parsesMapResponse() throws {
        let reply = Data([0, 130, 0, 0, 0, 0, 0, 1, 0xc3, 0xcb, 0xc3, 0xcc, 0, 0, 0x0e, 0x10])
        let mapping = try NATPMP.parseMapResponse(reply)
        #expect(mapping.internalPort == 50123)
        #expect(mapping.externalPort == 50124)
        #expect(mapping.lifetime == 3600)
        #expect(throws: NATPMP.Failure.malformed) { try NATPMP.parseMapResponse(Data([0, 129])) }
    }

    @Test func pcpRoundTrip() throws {
        let nonce = Data(1...12)
        let request = NATPMP.pcpMapRequest(clientIPv4: "192.168.1.20", internalPort: 50123,
                                           externalPort: 50123, lifetime: 3600, nonce: nonce)
        #expect(request.count == 60)
        #expect(Array(request.prefix(4)) == [2, 1, 0, 0])
        #expect(Array(request[8..<24]) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 168, 1, 20])
        #expect(request[24..<36] == nonce)
        #expect(request[36] == 6)

        // The server answers with the same layout, opcode | 0x80, result 0 and the assigned mapping.
        var reply = [UInt8](request)
        reply[1] = 0x81
        reply[3] = 0
        reply[42] = 0xc3; reply[43] = 0xcd
        reply.replaceSubrange(44..<60, with: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 203, 0, 113, 7])
        let mapping = try NATPMP.parsePCPMapResponse(Data(reply), nonce: nonce)
        #expect(mapping.externalAddress == "203.0.113.7")
        #expect(mapping.internalPort == 50123)
        #expect(mapping.externalPort == 50125)
        #expect(mapping.lifetime == 3600)

        // A reply for someone else's request is ignored.
        #expect(throws: NATPMP.Failure.malformed) {
            try NATPMP.parsePCPMapResponse(Data(reply), nonce: Data(repeating: 9, count: 12))
        }
    }
}

@Suite struct UPnPTests {
    @Test func readsLocationHeader() {
        let response = Data("HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\nLocation: http://192.168.1.1:5000/rootDesc.xml\r\nST: urn:schemas-upnp-org:service:WANIPConnection:1\r\n\r\n".utf8)
        #expect(UPnP.location(fromSSDP: response) == URL(string: "http://192.168.1.1:5000/rootDesc.xml"))
        #expect(UPnP.location(fromSSDP: Data("HTTP/1.1 200 OK\r\n\r\n".utf8)) == nil)
    }

    @Test func searchRequestIsWellFormed() {
        let text = String(decoding: UPnP.searchRequest(target: "urn:x"), as: UTF8.self)
        #expect(text.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        #expect(text.contains("ST: urn:x\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
    }

    @Test func findsWANServiceInDescription() {
        let xml = """
        <root><device><serviceList>
          <service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType>
            <controlURL>/ctl/L3F</controlURL></service>
          <service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
            <controlURL>/ctl/IPConn</controlURL></service>
        </serviceList></device></root>
        """
        let service = UPnP.service(fromDescription: xml, location: URL(string: "http://192.168.1.1:5000/rootDesc.xml")!)
        #expect(service?.type == "urn:schemas-upnp-org:service:WANIPConnection:1")
        #expect(service?.controlURL.absoluteString == "http://192.168.1.1:5000/ctl/IPConn")
    }

    @Test func followsOnlyTheRouterThatAnswered() {
        #expect(UPnP.isRouterURL(URL(string: "http://192.168.1.1:5000/rootDesc.xml")!))
        #expect(UPnP.isRouterURL(URL(string: "http://10.0.0.1/desc.xml")!))
        #expect(UPnP.isRouterURL(URL(string: "http://172.20.0.1/desc.xml")!))
        #expect(!UPnP.isRouterURL(URL(string: "file:///etc/hosts")!))
        #expect(!UPnP.isRouterURL(URL(string: "http://203.0.113.5/desc.xml")!))
        #expect(!UPnP.isRouterURL(URL(string: "https://192.168.1.1/desc.xml")!))

        let xml = """
        <service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
          <controlURL>http://203.0.113.5/ctl</controlURL></service>
        """
        #expect(UPnP.service(fromDescription: xml, location: URL(string: "http://192.168.1.1:5000/d.xml")!) == nil)
    }

    @Test func soapEnvelopeCarriesArguments() {
        let body = String(decoding: UPnP.soapEnvelope(
            action: "AddPortMapping", serviceType: "urn:schemas-upnp-org:service:WANIPConnection:1",
            arguments: UPnP.addPortMappingArguments(internalClient: "192.168.1.20", port: 50123, lifetime: 3600)
        ), as: UTF8.self)
        #expect(body.contains("<u:AddPortMapping xmlns:u=\"urn:schemas-upnp-org:service:WANIPConnection:1\">"))
        #expect(body.contains("<NewInternalClient>192.168.1.20</NewInternalClient>"))
        #expect(body.contains("<NewExternalPort>50123</NewExternalPort>"))
    }
}

@Suite struct ReachabilityTests {
    @Test func classifiesCarrierAndPrivateRanges() {
        for address in ["10.0.0.1", "172.16.5.4", "172.31.255.1", "192.168.0.1", "100.64.0.1", "100.127.3.3"] {
            #expect(Reachability.isCarrierOrPrivate(address), "\(address)")
        }
        for address in ["203.0.113.7", "172.32.0.1", "100.128.0.1", "8.8.8.8"] {
            #expect(!Reachability.isCarrierOrPrivate(address), "\(address)")
        }
    }

    @Test func publicEndpointOnlyWithoutCarrierNAT() {
        var reachability = Reachability(externalAddress: "203.0.113.7", externalPort: 50123, method: .natPMP)
        #expect(reachability.publicEndpoint == Endpoint(host: "203.0.113.7", port: 50123, kind: .ipv4Mapped))
        #expect(reachability.reachableFromInternet)
        reachability.behindCarrierNAT = true
        #expect(reachability.publicEndpoint == nil)
        #expect(!reachability.reachableFromInternet)
    }
}
