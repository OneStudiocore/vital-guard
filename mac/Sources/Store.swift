import Foundation
import SwiftUI
import AppKit
import SystemConfiguration

@MainActor
final class VitalsStore: ObservableObject {

    @Published private(set) var samples: [VitalSample] = []
    @Published var thresholds = Thresholds()
    @Published private(set) var serverRunning = false
    @Published private(set) var serverStatusText = "正在启动…"
    @Published private(set) var localAddress = "—"
    @Published private(set) var lastReceive: Date?
    @Published var now: Date = Date()
    @Published var alertText: String?
    @Published var showThresholds = false
    @Published var lastReceiptSummary: String = "等待手机推送"

    /// 体温纠偏结果（体温卡上用）
    @Published private(set) var tempEstimate: TempEstimate?
    /// 自己学出来的「读数偏高多少」，会跨次累积
    @Published private(set) var learnedBias: Double = UserDefaults.standard.double(forKey: "tempBias")
    /// 手腕皮温 → 核心体温的个人偏移（℃），手量一次就学一次
    @Published private(set) var wristOffset: Double = {
        let v = UserDefaults.standard.double(forKey: "wristOffset")
        return v == 0 ? 0.8 : v
    }()
    /// 偏移已经用多少次手量校准过
    @Published private(set) var wristCalibCount: Int = UserDefaults.standard.integer(forKey: "wristCalibCount")
    /// 刚手量的体温（20 分钟内压过一切推算，显示的就是本人报的数）
    @Published private(set) var manualTemp: Double? = UserDefaults.standard.object(forKey: "manualTemp") as? Double
    @Published private(set) var manualTempAt: Date? = (UserDefaults.standard.object(forKey: "manualTempAt") as? Double)
        .map { Date(timeIntervalSince1970: $0) }
    /// 手量后给界面的反馈话术
    @Published private(set) var calibNote: String = ""
    /// 手表听出来的咳嗽 / 擤鼻涕次数
    @Published private(set) var coughCount: Int = 0
    @Published private(set) var noseCount: Int = 0
    @Published private(set) var lastSoundAt: Date?
    @Published private(set) var lastSoundKind: String = ""
    /// 最近一次心电图（手表测、手机转发过来的）
    @Published private(set) var ecg: ECGRecord?

    private var sound: NSSound?
    private var lastAlertAt: Date?
    private var ticker: Timer?
    private var server: VitalsHTTPServer?
    private let historyURL: URL
    private let ecgURL: URL

    init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VitalGuard", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        historyURL = base.appendingPathComponent("history.jsonl")
        ecgURL = base.appendingPathComponent("ecg.json")
        loadHistory()
        loadECG()
        sound = NSSound(contentsOfFile: "/System/Library/Sounds/Sosumi.aiff", byReference: true)
        localAddress = Self.localIPv4()
        startServer()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    // MARK: - 服务

    func startServer() {
        let s = VitalsHTTPServer { [weak self] payload in
            Task { @MainActor in self?.handlePayload(payload) }
        } onECG: { [weak self] rec in
            Task { @MainActor in self?.ingestECG(rec) }
        } onStatus: { [weak self] ok, port in
            Task { @MainActor in
                guard let self else { return }
                self.serverRunning = ok
                self.serverStatusText = ok ? "监听中 · 端口 \(port)" : "端口被占用，换 8788"
                self.localAddress = Self.localIPv4()
            }
        }
        s.seedECG(ecg)
        s.start(port: 8787, fallbackPort: 8788)
        server = s
    }

    func refreshAddress() {
        localAddress = Self.localIPv4()
    }

    // MARK: - 心电图

    func ingestECG(_ rec: ECGRecord) {
        ecg = rec
        if let data = try? JSONEncoder().encode(rec) {
            try? data.write(to: ecgURL)
        }
        lastReceive = Date()
        lastReceiptSummary = "刚收到：心电图 \(rec.cls)"
    }

    private func loadECG() {
        guard let data = try? Data(contentsOf: ecgURL),
              let rec = try? JSONDecoder().decode(ECGRecord.self, from: data) else { return }
        ecg = rec
    }

    // MARK: - 数据入口

    func handlePayload(_ payload: [String: String]) {
        var got: [String] = []
        if let c = payload["cough"].flatMap({ Int(Double($0) ?? 0) }) { coughCount = max(coughCount, c) }
        if let n = payload["nose"].flatMap({ Int(Double($0) ?? 0) }) { noseCount = max(noseCount, n) }
        if let e = payload["evt"], !e.isEmpty {
            lastSoundKind = e.removingPercentEncoding ?? e
            lastSoundAt = Date()
        }
        for kind in VitalKind.allCases {
            for alias in kind.aliases {
                if let raw = payload[alias], let v = Double(raw), v.isFinite {
                    let normalized = kind == .spo2 && v <= 1.0 ? v * 100 : v
                    guard kind.plausibleRange.contains(normalized) else { continue }
                    ingest(kind: kind, value: normalized, source: payload["src"] ?? "手机")
                    got.append("\(kind.title) \(String(format: "%.\(kind.decimals)f", normalized))")
                    break
                }
            }
        }
        if !got.isEmpty {
            lastReceiptSummary = "刚收到：" + got.joined(separator: "、")
            lastReceive = Date()
        } else {
            lastReceiptSummary = "收到请求但没认到数值：" + payload.description
        }
    }

    func ingest(kind: VitalKind, value: Double, source: String) {
        let sample = VitalSample(kind: kind, value: value, timestamp: Date(), source: source)
        samples.append(sample)
        if samples.count > 5000 {
            samples.removeFirst(samples.count - 5000)
        }
        appendHistory(sample)
        recomputeEstimate()
        // 手量一次，就用「当前手腕皮温」把偏移校准一次
        if kind == .temperature { learnWristOffset(from: value) }
        evaluateAlert()
    }

    // MARK: - 手腕皮温 → 核心体温 的个人标定

    /// 手量读数与同时刻手腕皮温的差值就是这台表、这个人的固定偏移。
    /// 用指数滑动平均慢慢收敛，单次最多把偏移推动一半，防止一次夹错就带偏。
    func learnWristOffset(from manual: Double) {
        guard manual >= 34, manual <= 42 else { return }
        // 手量的数就是事实，先记下来，界面立刻显示它
        manualTemp = manual
        manualTempAt = Date()

        let w = latest(.wristTemp).flatMap { now.timeIntervalSince($0.timestamp) < 60 * 60 ? $0 : nil }
        guard let w, w.value >= 20, w.value <= 45 else {
            calibNote = "已记录 \(String(format: "%.1f", manual))℃，等手表发热腕温后就自动校准"
            recomputeManualCache()
            return
        }
        let residual = manual - w.value
        guard residual > -2.0, residual < 4.0 else {
            calibNote = "手量 \(String(format: "%.1f", manual))℃ 和腕温 \(String(format: "%.1f", w.value))℃ 差太多，先不改成"
            recomputeManualCache()
            return
        }
        let target = max(-0.5, min(2.5, residual))
        // 第一次直接贴到手量的数，之后才慢慢收，避免「输了数字但界面不动」
        let alpha = wristCalibCount == 0 ? 1.0 : 0.35
        wristOffset = ((wristOffset + alpha * (target - wristOffset)) * 100).rounded() / 100
        wristCalibCount += 1
        UserDefaults.standard.set(wristOffset, forKey: "wristOffset")
        UserDefaults.standard.set(wristCalibCount, forKey: "wristCalibCount")
        calibNote = String(format: "已校准：手腕 %.1f + %+.1f = %.1f℃（第 %d 次）",
                           w.value, wristOffset, w.value + wristOffset, wristCalibCount)
        recomputeManualCache()
    }

    private func recomputeManualCache() {
        UserDefaults.standard.set(manualTemp, forKey: "manualTemp")
        UserDefaults.standard.set(manualTempAt?.timeIntervalSince1970, forKey: "manualTempAt")
        recomputeEstimate()
        publishLatestExtra()
    }

    /// 手腕推算的核心体温
    func wristCoreEstimate() -> Double? {
        guard let w = latest(.wristTemp), now.timeIntervalSince(w.timestamp) < 30 * 60 else { return nil }
        return w.value + wristOffset
    }

    /// 体温卡上显示「这个数字怎么来的」
    func tempSourceText() -> String {
        if let at = manualTempAt, now.timeIntervalSince(at) < 20 * 60 {
            return String(format: "手量 %.1f（校准 %d 次）", manualTemp ?? 0, wristCalibCount)
        }
        if let w = latest(.wristTemp), wristCoreEstimate() != nil {
            return String(format: "手腕 %.1f + %.1f（校准 %d 次）", w.value, wristOffset, wristCalibCount)
        }
        return "没数据"
    }

    // MARK: - 体温纠偏

    func recomputeEstimate() {
        tempEstimate = computeEstimate()
    }

    private func computeEstimate() -> TempEstimate? {
        guard let obs = latest(.temperature) else { return nil }

        let hrSeries = samples.filter {
            $0.kind == .heartRate && $0.timestamp > now.addingTimeInterval(-8 * 3600)
        }
        let temps = samples.filter {
            $0.kind == .temperature && $0.timestamp > now.addingTimeInterval(-12 * 3600)
        }

        // 手表的手腕皮温：只在睡眠中采，用「相对今晚基线」的偏差才有意义
        let wristSeries = samples.filter {
            $0.kind == .wristTemp && $0.timestamp > now.addingTimeInterval(-12 * 3600)
        }
        var wristDev: Double?
        if let w = wristSeries.last?.value {
            wristDev = wristSeries.count >= 2 ? w - TempMath.median(wristSeries.map(\.value)) : 0
        }

        guard hrSeries.count >= 5, temps.count >= 2 else {
            return TempEstimate(observed: obs.value, corrected: obs.value, predicted: obs.value,
                                hrNow: hrSeries.last?.value ?? 0, hrBase: 0,
                                bias: learnedBias, residual: 0, kind: .insufficient,
                                wristDev: wristDev)
        }

        // 静息心率基线：取最低 30% 的中位数，不容易被一阵心慌带跑
        let sortedHR = hrSeries.map(\.value).sorted()
        let lowCount = max(3, Int(Double(sortedHR.count) * 0.3))
        let hrBase = TempMath.median(Array(sortedHR.prefix(lowCount)))

        // 当前心率：优先用读数前后 6 分钟内的
        let around = hrSeries.filter { abs($0.timestamp.timeIntervalSince(obs.timestamp)) <= 360 }
        let hrNow = around.isEmpty
            ? (hrSeries.last?.value ?? hrBase)
            : TempMath.median(around.map(\.value))

        // 体温基线：取最低 3 个读数，假定夜里至少有一次是没捂被子的
        let tempBase = TempMath.median(Array(temps.map(\.value).sorted().prefix(3)))

        // 心率换算成体温时封个上限：线性外推推到 40℃ 以上就没意义了
        let rise = min(2.0, max(-0.5, (hrNow - hrBase) / TempMath.bpmPerDegree))
        let predicted = tempBase + rise
        let debiased = obs.value - learnedBias
        let residual = debiased - predicted
        let hrRise = hrNow - hrBase

        var kind: EstimateKind = .normal
        var corrected = obs.value

        if residual > 0.25 {
            if hrRise >= 6 {
                // 心率也上去了，基本是真烧，只轻微收敛
                corrected = obs.value - residual * 0.15
                kind = .hrSupported
            } else {
                // 只有体温跳、心率没动 → 外部热源（被窝、暖水袋、刚运动完）
                corrected = predicted + residual * 0.22
                kind = .likelyTrapped
            }
        } else if residual < -0.25 {
            if hrRise >= 6 {
                // 心率高、体温没到推算值：差得不多就还是信读数，差太多才提示「心率另有原因」
                corrected = obs.value
                kind = residual < -0.6 ? .hrHighTempLow : .hrSupported
            } else {
                corrected = predicted + residual * 0.3
                kind = .lowReading
            }
        }

        // 兜底：单次最多挪 0.8℃，宁可少修也不要凭推算把一个真高烧按下去
        let maxShift = 0.8
        corrected = min(max(corrected, obs.value - maxShift), obs.value + maxShift)

        return TempEstimate(observed: obs.value,
                            corrected: (corrected * 100).rounded() / 100,
                            predicted: (predicted * 100).rounded() / 100,
                            hrNow: hrNow, hrBase: hrBase,
                            bias: learnedBias, residual: residual, kind: kind,
                            wristDev: wristDev)
    }

    private func learn(from e: TempEstimate) {
        let next = min(1.2, max(-1.2, learnedBias * 0.75 + e.residual * 0.25))
        learnedBias = (next * 100).rounded() / 100
        UserDefaults.standard.set(learnedBias, forKey: "tempBias")
    }

    func resetBias() {
        learnedBias = 0
        UserDefaults.standard.set(0.0, forKey: "tempBias")
        recomputeEstimate()
    }

    /// 显示 / 报警 / 上报统一走这里：手量优先，其次腕温 + 个人偏移
    func effectiveTemp() -> Double? {
        if let m = manualTemp, let at = manualTempAt, now.timeIntervalSince(at) < 20 * 60 {
            return m
        }
        return wristCoreEstimate()
    }

    // MARK: - 查询

    func latest(_ kind: VitalKind) -> VitalSample? {
        samples.last { $0.kind == kind }
    }

    func series(_ kind: VitalKind, within seconds: TimeInterval) -> [VitalSample] {
        let cutoff = now.addingTimeInterval(-seconds)
        return samples.filter { $0.kind == kind && $0.timestamp >= cutoff }
    }

    func level(for kind: VitalKind) -> Level {
        guard let s = latest(kind) else { return .stale }
        if now.timeIntervalSince(s.timestamp) > kind.staleAfter { return .stale }
        let value = kind == .temperature ? (effectiveTemp() ?? s.value) : s.value
        return thresholds.level(for: kind, value: value)
    }

    func ageText(for kind: VitalKind) -> String {
        guard let s = latest(kind) else { return "还没数据" }
        let d = max(0, now.timeIntervalSince(s.timestamp))
        if d < 60 { return "\(Int(d)) 秒前" }
        if d < 3600 { return "\(Int(d / 60)) 分钟前" }
        return "\(Int(d / 3600)) 小时前"
    }

    func overallLevel() -> Level {
        VitalKind.metricCases.map { level(for: $0) }.max { $0.rank < $1.rank } ?? .ok
    }

    // MARK: - 定时器

    /// 把 Mac 算好的体温丢进 /latest，iPhone 不用自己猜
    func publishLatestExtra() {
        var extra: [String: String] = ["toff": String(format: "%.2f", wristOffset)]
        if let t = effectiveTemp() { extra["temp"] = String(format: "%.2f", t) }
        if let w = latest(.wristTemp)?.value { extra["wabs"] = String(format: "%.2f", w) }
        server?.setExtra(extra)
    }

    private func tick() {
        now = Date()
        recomputeEstimate()
        publishLatestExtra()
        evaluateAlert()
    }

    private func evaluateAlert() {
        let worst = overallLevel()
        if worst == .crit {
            let parts = VitalKind.metricCases.compactMap { kind -> String? in
                guard level(for: kind) == .crit, let s = latest(kind) else { return nil }
                if kind == .temperature {
                    let t = effectiveTemp() ?? s.value
                    return "体温 \(String(format: "%.1f", t))°C"
                }
                return "\(kind.title) \(s.valueText)\(kind.unit)"
            }
            alertText = parts.isEmpty ? "指标异常" : parts.joined(separator: " · ")
            let due = lastAlertAt == nil || now.timeIntervalSince(lastAlertAt!) > 60
            if due {
                lastAlertAt = now
                sound?.stop()
                sound?.play()
                NSApp.requestUserAttention(.criticalRequest)
            }
        } else if overallLevel() != .warn {
            alertText = nil
        } else {
            alertText = nil
        }
    }

    // MARK: - 持久化

    private func appendHistory(_ sample: VitalSample) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(sample) else { return }
        var line = data
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: historyURL) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: historyURL)
        }
    }

    private func loadHistory() {
        guard let text = try? String(contentsOf: historyURL, encoding: .utf8) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        var loaded: [VitalSample] = []
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let s = try? dec.decode(VitalSample.self, from: data) else { continue }
            if s.timestamp >= cutoff, s.kind.plausibleRange.contains(s.value) { loaded.append(s) }
        }
        samples = loaded.sorted { $0.timestamp < $1.timestamp }
        if let last = samples.last { lastReceive = last.timestamp }
    }

    func clearHistory() {
        samples.removeAll()
        try? FileManager.default.removeItem(at: historyURL)
        lastReceive = nil
        lastReceiptSummary = "已清空"
        alertText = nil
    }

    // MARK: - 本机地址

    nonisolated static func localIPv4() -> String {
        // 先问系统「默认路由走哪块网卡」，再取那块网卡的地址。
        // 自己遍历网卡容易拿到 awdl0、虚拟网桥这类不是主用的地址，手机就连不上。
        var primary: String?
        if let store = SCDynamicStoreCreate(nil, "VitalGuard" as CFString, nil, nil),
           let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            primary = dict["PrimaryInterface"] as? String
        }

        var result = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        var fallback: String?
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            let flags = cur.pointee.ifa_flags
            if let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               (flags & UInt32(IFF_UP)) != 0, (flags & UInt32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if let p = primary, name == p {
                        result = ip
                    } else if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        fallback = ip
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        if result == "127.0.0.1", let f = fallback { result = f }
        return result
    }
}
