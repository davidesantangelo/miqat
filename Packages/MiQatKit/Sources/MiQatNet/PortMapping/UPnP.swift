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
                  let url = URL(string: control, relativeTo: location)?.absoluteURL,
                  // The calls go to the router that answered, never to a host its description names.
                  url.scheme == "http", url.host == location.host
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
                guard let location = location(fromSSDP: reply), isRouterURL(location),
                      let description = await fetch(location),
                      let service = service(fromDescription: description, location: location)
                else { continue }
                return service
            }
        }
        return nil
    }

    /// Any device on the LAN can answer SSDP: only a plain HTTP address on the local network is followed.
    static func isRouterURL(_ url: URL) -> Bool {
        guard url.scheme == "http", let host = url.host else { return false }
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        let lower = host.lowercased()
        return lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd")
    }

    /// The device description, given up on after 3 seconds or 64 KB.
    static func fetch(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "GET"
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= 64 * 1024 else { return nil }
            }
        } catch {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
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
