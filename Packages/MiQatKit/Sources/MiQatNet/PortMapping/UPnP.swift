import Foundation

/// UPnP Internet Gateway Device: SSDP discovery and the SOAP calls MiQat needs.
public enum UPnP {
    static let ssdpGroup = "239.255.255.250"
    static let ssdpPort: UInt16 = 1900
    static let searchTargets = [
        "urn:schemas-upnp-org:service:WANIPConnection:2",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ]

    struct Service: Equatable {
        let type: String
        let controlURL: URL
    }

    static func searchRequest(target: String) -> Data {
        Data("""
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 2\r
        ST: \(target)\r
        \r

        """.utf8)
    }

    /// The LOCATION header of an SSDP response.
    static func location(fromSSDP response: Data) -> URL? {
        let text = String(decoding: response, as: UTF8.self)
        for line in text.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "location" {
                return URL(string: parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// Finds the first WANIPConnection/WANPPPConnection service and its absolute control URL.
    static func service(fromDescription xml: String, location: URL) -> Service? {
        var rest = Substring(xml)
        while let start = rest.range(of: "<service>") {
            guard let end = rest.range(of: "</service>", range: start.upperBound..<rest.endIndex) else { break }
            let block = String(rest[start.upperBound..<end.lowerBound])
            rest = rest[end.upperBound...]
            guard let type = tag("serviceType", in: block),
                  type.contains("WANIPConnection") || type.contains("WANPPPConnection"),
                  let control = tag("controlURL", in: block),
                  let url = URL(string: control, relativeTo: location)?.absoluteURL
            else { continue }
            return Service(type: type, controlURL: url)
        }
        return nil
    }

    static func tag(_ name: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(name)>"),
              let close = xml.range(of: "</\(name)>", range: open.upperBound..<xml.endIndex)
        else { return nil }
        return xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func soapEnvelope(action: String, serviceType: String, arguments: [(String, String)]) -> Data {
        let args = arguments.map { "<\($0.0)>\($0.1)</\($0.0)>" }.joined()
        return Data("""
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action) xmlns:u="\(serviceType)">\(args)</u:\(action)></s:Body>
        </s:Envelope>
        """.utf8)
    }

    static func addPortMappingArguments(internalClient: String, port: UInt16, lifetime: UInt32) -> [(String, String)] {
        [
            ("NewRemoteHost", ""),
            ("NewExternalPort", "\(port)"),
            ("NewProtocol", "TCP"),
            ("NewInternalPort", "\(port)"),
            ("NewInternalClient", internalClient),
            ("NewEnabled", "1"),
            ("NewPortMappingDescription", "MiQat"),
            ("NewLeaseDuration", "\(lifetime)"),
        ]
    }

    /// Discovers the gateway's WAN service over SSDP.
    static func discover(timeout: TimeInterval = 2) async -> Service? {
        for target in searchTargets {
            let replies = (try? await UDPClient.multicast(group: ssdpGroup, port: ssdpPort,
                                                          payload: searchRequest(target: target),
                                                          timeout: timeout)) ?? []
            for reply in replies {
                guard let location = location(fromSSDP: reply),
                      let fetched = try? await URLSession.shared.data(from: location),
                      let service = service(fromDescription: String(decoding: fetched.0, as: UTF8.self),
                                            location: location)
                else { continue }
                return service
            }
        }
        return nil
    }

    static func call(_ service: Service, action: String, arguments: [(String, String)]) async throws -> String {
        var request = URLRequest(url: service.controlURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service.type)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = soapEnvelope(action: action, serviceType: service.type, arguments: arguments)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw NATPMP.Failure.resultCode((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
