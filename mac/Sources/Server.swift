import Foundation
import Network

/// 极简 HTTP 服务器：只做一件事——从手机上接收一行生命体征数据。
/// 支持三种投递方式，怎么方便怎么来：
///   GET  /vitals?hr=88&spo2=97&temp=38.2
///   POST /vitals  {"hr":88,"spo2":97,"temp":38.2}
///   POST /vitals  hr=88&spo2=97&temp=38.2
final class VitalsHTTPServer {

    private let queue = DispatchQueue(label: "vitalguard.http")
    private var listener: NWListener?
    private let onPayload: ([String: String]) -> Void
    private let onStatus: (Bool, UInt16) -> Void
    /// 最近一次收到的数值，供 iPhone 轮询 /latest 取快照
    private var latest: [String: String] = [:]
    private var latestAt: Double = 0
    /// Mac 自己算出来的东西（校准后的体温等），/latest 一起带出去给 iPhone
    private var extraLatest: [String: String] = [:]
    private var extraAt: Double = 0
    func setExtra(_ d: [String: String]) {
        latestLock.lock()
        extraLatest.merge(d) { _, n in n }
        extraAt = Date().timeIntervalSince1970
        latestLock.unlock()
    }
    private let latestLock = NSLock()
    /// 只发给某一台手机的测试警报（target 是手机名，比如「影视飓风」）
    private var testAlert: (target: String, payload: [String: String], until: Double)?
    /// 最近一次心电图，手机 POST 进来，手表和网页从 /ecg 取
    private var ecg: ECGRecord?
    private let onECG: (ECGRecord) -> Void

    init(onPayload: @escaping ([String: String]) -> Void,
         onECG: @escaping (ECGRecord) -> Void = { _ in },
         onStatus: @escaping (Bool, UInt16) -> Void) {
        self.onPayload = onPayload
        self.onECG = onECG
        self.onStatus = onStatus
    }

    /// 启动时把上次存的心电图喂回来，重启也能看
    func seedECG(_ rec: ECGRecord?) {
        latestLock.lock()
        ecg = rec
        latestLock.unlock()
    }

    func start(port: UInt16, fallbackPort: UInt16?) {
        if listen(port: port) { return }
        if let fb = fallbackPort, listen(port: fb) { return }
        onStatus(false, port)
    }

    @discardableResult
    private func listen(port: UInt16) -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = true
        do {
            let l = try NWListener(using: params, on: nwPort)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.onStatus(true, port)
                case .failed, .cancelled:
                    self?.onStatus(false, port)
                default:
                    break
                }
            }
            l.start(queue: queue)
            listener = l
            return true
        } catch {
            return false
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveLoop(conn, buffer: Data())
    }

    private func receiveLoop(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data, !data.isEmpty { buf.append(data) }

            if let (head, body) = Self.splitRequest(buf) {
                if Self.isAnalyze(head) {
                    self.handleAnalyze(head: head, body: body, conn: conn)
                    return
                }
                let reply = self.process(head: head, body: body)
                self.send(reply, on: conn)
                return
            }
            if isComplete || error != nil {
                conn.cancel()
                return
            }
            if buf.count > 1_000_000 {
                conn.cancel()
                return
            }
            self.receiveLoop(conn, buffer: buf)
        }
    }

    /// 返回 (请求头字符串, 请求体字符串)，请求不完整时返回 nil
    private static func splitRequest(_ data: Data) -> (String, String)? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else {
            // 也兼容只用 \n\n 结尾的极简请求
            if let alt = data.range(of: Data("\n\n".utf8)) {
                let head = String(decoding: data[..<alt.lowerBound], as: UTF8.self)
                let body = String(decoding: data[alt.upperBound...], as: UTF8.self)
                return (head, body)
            }
            return nil
        }
        let head = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
        let bodyStart = headerEnd.upperBound
        var need = 0
        for line in head.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased().trimmingCharacters(in: .whitespaces) == "content-length" {
                need = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let available = data.count - bodyStart
        if available < need { return nil }
        let body = String(decoding: data[bodyStart..<(bodyStart + available)], as: UTF8.self)
        return (head, body)
    }

    // MARK: - AI 分析（走本机 Ollama，结果以 JSON 回给手机）

    private static func firstLine(_ head: String) -> String {
        head.split(separator: "\r\n").first.map(String.init)
            ?? head.split(separator: "\n").first.map(String.init)
            ?? ""
    }

    private static func isAnalyze(_ head: String) -> Bool {
        firstLine(head).contains("/analyze")
    }

    private static func requestPath(_ head: String) -> String {
        let parts = firstLine(head).split(separator: " ")
        return parts.count > 1 ? String(parts[1]) : "/"
    }

    private func handleAnalyze(head: String, body: String, conn: NWConnection) {
        var pairs: [String: String] = [:]
        let path = Self.requestPath(head)
        if let q = path.firstIndex(of: "?") {
            pairs.merge(parsePairs(String(path[path.index(after: q)...]))) { a, _ in a }
        }
        if !body.isEmpty {
            pairs.merge(parsePairs(body)) { _, b in b }
        }

        let packet = VitalPacket(pairs)
        guard !packet.isEmpty else {
            send(response(status: "400 Bad Request",
                          body: #"{"ok":false,"error":"没有可分析的数据"}"#), on: conn)
            return
        }

        Task {
            let analysis = await OllamaAnalyzer.shared.analyze(packet)
            self.send(self.response(status: "200 OK", body: analysis.jsonString()), on: conn)
        }
    }

    // MARK: - 路由

    private func process(head: String, body: String) -> String {
        let firstLine = head.split(separator: "\r\n").first.map(String.init)
            ?? head.split(separator: "\n").first.map(String.init)
            ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        let path = parts.count > 1 ? String(parts[1]) : "/"

        if method == "OPTIONS" {
            return response(status: "204 No Content", body: "")
        }
        // 把请求行记一份，排查「手机到底有没有来取」用
        let stamp = Date().timeIntervalSince1970
        if let h = FileHandle(forWritingAtPath: "/tmp/vg_requests.log") {
            h.seekToEndOfFile()
            h.write("\(String(format: "%.0f", stamp)) \(method) \(path)\n".data(using: .utf8) ?? Data())
            h.closeFile()
        } else {
            FileManager.default.createFile(atPath: "/tmp/vg_requests.log", contents: nil)
        }

        if path == "/" || path.hasPrefix("/index.html") {
            return response(status: "200 OK", body: Dashboard.html, type: "text/html; charset=utf-8")
        }

        if path.hasPrefix("/health") {
            let json = #"{"ok":true,"app":"VitalGuard","endpoints":["/vitals","/analyze"]}"#
            return response(status: "200 OK", body: json)
        }

        if path.hasPrefix("/ecg") {
            if method == "POST" {
                guard let rec = Self.decodeECG(body) else {
                    return response(status: "400 Bad Request", body: #"{"ok":false,"error":"心电图解析失败"}"#)
                }
                latestLock.lock()
                ecg = rec
                latestLock.unlock()
                onECG(rec)
                return response(status: "200 OK", body: "{\"ok\":true,\"points\":\(rec.mv.count)}")
            }
            latestLock.lock()
            let rec = ecg
            latestLock.unlock()
            guard let rec else {
                return response(status: "200 OK", body: #"{"ok":false,"note":"还没有心电图"}"#)
            }
            return response(status: "200 OK", body: Self.encodeECG(rec))
        }

        if path.hasPrefix("/latest") {
            var dev = ""
            if let qIndex = path.firstIndex(of: "?") {
                dev = ((parsePairs(String(path[path.index(after: qIndex)...]))["dev"]) ?? "").removingPercentEncoding ?? ""
            }
            latestLock.lock()
            var snap = latest
            snap.merge(extraLatest) { _, n in n }
            let at = max(latestAt, extraAt)
            // 定向测试警报：只有名字对上的那台手机能拿到
            if let t = testAlert {
                if t.until > Date().timeIntervalSince1970, !dev.isEmpty, dev == t.target {
                    snap.merge(t.payload) { _, n in n }
                } else if t.until <= Date().timeIntervalSince1970 {
                    testAlert = nil
                }
            }
            latestLock.unlock()
            var parts: [String] = []
            for (k, v) in snap.sorted(by: { $0.key < $1.key }) {
                let val = Double(v).map { String(format: "%.2f", $0) } ?? "\"\(v)\""
                parts.append("\"\(k)\":\(val)")
            }
            parts.append("\"ts\":\(String(format: "%.0f", at))")
            let json = "{" + parts.joined(separator: ",") + "}"
            return response(status: "200 OK", body: json)
        }

        if path.hasPrefix("/vitals") || path.hasPrefix("/?") {
            var payload: [String: String] = [:]
            if let qIndex = path.firstIndex(of: "?") {
                let query = String(path[path.index(after: qIndex)...])
                payload.merge(parsePairs(query)) { a, _ in a }
            }
            if !body.isEmpty {
                payload.merge(parsePairs(body)) { _, b in b }
            }
            if payload.isEmpty {
                let json = #"{"ok":false,"error":"没有识别到 hr / spo2 / temp 任一参数"}"#
                return response(status: "400 Bad Request", body: json)
            }
            if let rawTarget = payload["only"] {
                // 定向测试：只给这一台手机，不污染全局读数
                let target = rawTarget.removingPercentEncoding ?? rawTarget
                var body = payload
                body.removeValue(forKey: "only")
                latestLock.lock()
                testAlert = (target: target, payload: body, until: Date().timeIntervalSince1970 + 180)
                latestLock.unlock()
                let json = "{\"ok\":true,\"only\":\"\(target)\",\"seconds\":180}"
                return response(status: "200 OK", body: json)
            }
            onPayload(payload)
            latestLock.lock()
            latest.merge(payload) { _, new in new }
            latestAt = Date().timeIntervalSince1970
            latestLock.unlock()
            let keys = payload.keys.sorted().joined(separator: ",")
            let json = "{\"ok\":true,\"received\":\"\(keys)\"}"
            return response(status: "200 OK", body: json)
        }

        return response(status: "404 Not Found", body: #"{"ok":false}"#)
    }

    /// 心电图走真 JSON：波形是数组，key=value 那套解析不了
    private static func decodeECG(_ body: String) -> ECGRecord? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let at = (obj["at"] as? Double) ?? Date().timeIntervalSince1970
        let cls = (obj["cls"] as? String) ?? "未判读"
        let hr = obj["hr"] as? Double
        let hz = obj["hz"] as? Double
        let mv = (obj["mv"] as? [Double]) ?? ((obj["mv"] as? [NSNumber])?.map { $0.doubleValue } ?? [])
        guard !mv.isEmpty else { return nil }
        return ECGRecord(at: Date(timeIntervalSince1970: at), cls: cls, hr: hr, hz: hz, mv: mv)
    }

    private static func encodeECG(_ rec: ECGRecord) -> String {
        let mv = rec.mv.map { String(format: "%.3f", $0) }.joined(separator: ",")
        let hr = rec.hr.map { String(format: "%.0f", $0) } ?? "0"
        let hz = rec.hz.map { String(format: "%.0f", $0) } ?? "0"
        let cls = rec.cls.replacingOccurrences(of: "\"", with: "'")
        return "{\"ok\":true,\"at\":\(String(format: "%.0f", rec.at.timeIntervalSince1970)),\"cls\":\"\(cls)\",\"hr\":\(hr),\"hz\":\(hz),\"n\":\(rec.mv.count),\"mv\":[\(mv)]}"
    }

    /// 同时兼容 JSON、key=value&、key:value 三种写法
    private func parsePairs(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let cleaned = text
            .replacingOccurrences(of: "{", with: " ")
            .replacingOccurrences(of: "}", with: " ")
            .replacingOccurrences(of: "\"", with: " ")
            .replacingOccurrences(of: "&", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "\n", with: ",")
        for chunk in cleaned.split(separator: ",") {
            let piece = chunk.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            let separators: [Character] = [":", "="]
            guard let sepIndex = piece.firstIndex(where: { separators.contains($0) }) else { continue }
            let key = piece[..<sepIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = piece[piece.index(after: sepIndex)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !value.isEmpty {
                out[key] = value
            }
        }
        return out
    }

    // MARK: - 输出

    private func response(status: String, body: String, type: String = "application/json; charset=utf-8") -> String {
        let bytes = body.data(using: .utf8)?.count ?? 0
        return """
        HTTP/1.1 \(status)\r
        Content-Type: \(type)\r
        Access-Control-Allow-Origin: *\r
        Access-Control-Allow-Headers: *\r
        Cache-Control: no-store\r
        Connection: close\r
        Content-Length: \(bytes)\r
        \r
        \(body)
        """
    }

    private func send(_ text: String, on conn: NWConnection) {
        conn.send(content: Data(text.utf8), completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}
