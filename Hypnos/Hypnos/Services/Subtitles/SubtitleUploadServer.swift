/*
 Hypnos - receive a subtitle file from a phone or Mac on the same network

 For Apple TV, which has no file picker. While the "Send From Phone" sheet is
 open this serves one small page on the local network (a random port, a random
 path token): a file input that posts the chosen .srt, .vtt or .zip back. The
 TV shows the address as text and a QR code. Only the sheet's lifetime is
 served, one file is taken per upload, and nothing but a subtitle-sized body
 (up to 4 MB) is read. Needs the Local Network permission the app already asks
 for (Device Setup uses the same).
 */

import Foundation
import Network

@MainActor
@Observable
final class SubtitleUploadServer {
    /// `http://192.168.1.20:49321/k3j…`, once listening and on a network.
    private(set) var address: String?
    private(set) var failure: String?
    /// Called on the main actor with each file that arrives: its bytes and its name.
    var onFile: (@MainActor (Data, String) -> Void)?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let token = String((0 ..< 10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    @ObservationIgnored private let maximumBody = 4_000_000

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: .tcp)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue, let host = Self.localAddress() {
                            self.address = "http://\(host):\(port)/\(self.token)"
                        } else {
                            self.failure = String(localized: "This Apple TV isn't on a network.")
                        }
                    case .failed(let error):
                        self.failure = error.localizedDescription
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in self?.serve(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            failure = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        address = nil
    }

    // MARK: - HTTP

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        let request = Request(token: token, maximumBody: maximumBody)
        receive(on: connection, request: request)
    }

    /// One connection's bytes so far; only touched on the main actor (the listener's queue is main).
    private final class Request: @unchecked Sendable {
        var buffer = Data()
        let token: String
        let maximumBody: Int
        init(token: String, maximumBody: Int) { self.token = token; self.maximumBody = maximumBody }
    }

    private func receive(on connection: NWConnection, request: Request) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor [weak self] in
                guard let self else { connection.cancel(); return }
                if let data { request.buffer.append(data) }
                if error != nil { connection.cancel(); return }
                switch self.parse(request) {
                case .needMore:
                    if isComplete { connection.cancel() } else { self.receive(on: connection, request: request) }
                case .reply(let status, let type, let body):
                    self.send(status: status, type: type, body: body, on: connection)
                case .upload(let body, let name):
                    self.onFile?(body, name)
                    self.send(status: "200 OK", type: "text/plain; charset=utf-8", body: Data("Sent to the Apple TV.".utf8), on: connection)
                }
            }
        }
    }

    private enum Parsed {
        case needMore
        case reply(String, String, Data)
        case upload(Data, String)
    }

    private func parse(_ request: Request) -> Parsed {
        guard let end = request.buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return request.buffer.count > 16_384 ? .reply("431 Request Header Fields Too Large", "text/plain", Data()) : .needMore
        }
        let head = String(decoding: request.buffer[..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return .reply("400 Bad Request", "text/plain", Data()) }
        let method = String(parts[0]), path = String(parts[1])
        guard path == "/\(request.token)" else { return .reply("404 Not Found", "text/plain", Data("Not found".utf8)) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        if method == "GET" { return .reply("200 OK", "text/html; charset=utf-8", Data(Self.page.utf8)) }
        guard method == "POST" else { return .reply("405 Method Not Allowed", "text/plain", Data()) }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard length > 0, length <= request.maximumBody else {
            return .reply("413 Content Too Large", "text/plain", Data("A subtitle file is under 4 MB.".utf8))
        }
        let have = request.buffer.count - end.upperBound
        guard have >= length else { return .needMore }
        let body = request.buffer.subdata(in: end.upperBound ..< end.upperBound + length)
        let name = headers["x-filename"].flatMap { $0.removingPercentEncoding } ?? "Subtitles.srt"
        return .upload(body, name)
    }

    private func send(status: String, type: String, body: Data, on connection: NWConnection) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Send subtitles</title>
    <style>body{font:18px -apple-system,system-ui,sans-serif;margin:2rem;max-width:30rem}
    button,input{font:inherit;margin-top:1rem}button{padding:.7rem 1.2rem}#s{margin-top:1rem;color:#06c}</style></head>
    <body><h2>Send subtitles to the Apple TV</h2>
    <p>Choose an SRT, WebVTT or ZIP file.</p>
    <input id="f" type="file" accept=".srt,.vtt,.zip,text/plain,application/zip"><br>
    <button id="b">Send</button><div id="s"></div>
    <script>
    document.getElementById('b').onclick=async()=>{
      const f=document.getElementById('f').files[0],s=document.getElementById('s');
      if(!f){s.textContent='Choose a file first.';return}
      s.textContent='Sending…';
      try{const r=await fetch(location.pathname,{method:'POST',headers:{'X-Filename':encodeURIComponent(f.name)},body:f});
      s.textContent=await r.text()}catch(e){s.textContent='Failed: '+e}
    };
    </script></body></html>
    """

    /// This device's IPv4 address on Wi-Fi or Ethernet.
    private static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: String?
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard interface.ifa_addr?.pointee.sa_family == UInt8(AF_INET),
                  Int32(interface.ifa_flags) & IFF_UP != 0, Int32(interface.ifa_flags) & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                found = String(cString: host)
                if name == "en0" { break }
            }
        }
        return found
    }
}
