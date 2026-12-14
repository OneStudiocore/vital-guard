import Foundation
import HealthKit
import UIKit
import WatchConnectivity
import AudioToolbox
import AVFoundation
import Network
import UserNotifications
import AlarmKit

/// AlarmKit 要求元数据类型，空着就行
struct VitalAlarmMeta: AlarmMetadata {}

struct Reading: Identifiable {
    var id: String { key }
    var key: String
    var title: String
    var unit: String
    var value: Double
    var at: Date
    var decimals: Int
}

@MainActor
final class HealthManager: NSObject, ObservableObject {

    // 基本状态
    @Published var authorized = false
    @Published var running = false
    @Published var readings: [Reading] = []
    @Published var log: [String] = []
    @Published var sentCount = 0
    @Published var lastPush: Date?
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }

    // 手表实时
    @Published var watchReachable = false
    @Published var liveHR: Double = 0
    @Published var liveHRAt: Date?
    @Published var watchSentCount = 0
    @Published var wristDev: Double?
    @Published var wristAbsTemp: Double?

    // 心电图（手表测完自动进健康，这里捞摘要）
    @Published var ecgClass: String?
    @Published var ecgBPM: Double?
    @Published var ecgAt: Date?
    /// 那次心电图的波形（毫伏，已降采样），只在本机和 Mac 上看，不发云端
    @Published var ecgWave: [Double] = []
    @Published var ecgHz: Double = 0
    private var lastECGPushedAt: Date?

    // 两端分析
    @Published var localAI: String = ""
    @Published var macAI: AIAnalysis?
    @Published var aiAt: Date?
    @Published var analyzing = false

    // 第二路：环境温度（可手输 / 以后接蓝牙温湿度计）
    @Published var ambientTemp: Double? {
        didSet {
            if let a = ambientTemp { UserDefaults.standard.set(a, forKey: "ambientTemp") }
            evalFusion()
        }
    }

    // 判定 & 报警
    @Published var fusion: FusionResult?
    @Published var alerting = false
    @Published var alarmMuted = false
    @Published var alarmFiredCount = 0

    private let store = HKHealthStore()
    private var timer: Timer?
    private let interval: TimeInterval = 30
    private var lastSent: [String: Date] = [:]
    private var lastWristSampleDate: Date?

    // 报警音频
    private var chime: AVAudioPlayer?
    private var keepAlive: AVAudioPlayer?
    private var alarmKitID: UUID?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var audioWatchInstalled = false
    private var vibrateTimer: Timer?
    private var pushDebounce: Date?
    private var latestTimer: Timer?
    private var lastMacPull: Date?

    /// Mac 中继状态：iPhone 靠这个判断「数据在不在路上」，不再等手表直连
    @Published var macOnline = false
    @Published var lastMacSync: Date?
    @Published var macError: String = ""
    /// Mac 上最新一条手表数据的年龄（秒）
    @Published var macDataAge: Double = .infinity

    /// 最近一次成功从「健康库」取到的手表数据
    @Published var lastHealthPull: Date?

    // 局域网直收：手表在同一个 Wi-Fi 里会直接把包甩到手机上，这条最近就优先用它
    @Published var lanLastAt: Date?
    @Published var lanPackets = 0

    // 声音事件（手表上判的，只传次数和时间，不传音频）
    @Published var coughCount = 0
    @Published var noseCount = 0
    @Published var lastSoundKind: String?
    @Published var lastSoundAt: Date?
    private var lanListener: NWListener?

    private struct Metric {
        let key: String
        let title: String
        let unit: String
        let decimals: Int
        let type: HKQuantityType?
        let unitObject: HKUnit
    }

    private lazy var metrics: [Metric] = {
        var list: [Metric] = []
        list.append(Metric(key: "hr", title: "心率", unit: "bpm", decimals: 0,
                           type: HKQuantityType.quantityType(forIdentifier: .heartRate),
                           unitObject: HKUnit(from: "count/min")))
        list.append(Metric(key: "spo2", title: "血氧", unit: "%", decimals: 0,
                           type: HKQuantityType.quantityType(forIdentifier: .oxygenSaturation),
                           unitObject: HKUnit.percent()))
        list.append(Metric(key: "temp", title: "体温", unit: "°C", decimals: 1,
                           type: HKQuantityType.quantityType(forIdentifier: .bodyTemperature),
                           unitObject: HKUnit.degreeCelsius()))
        return list
    }()

    override init() {
        serverURL = UserDefaults.standard.string(forKey: "serverURL") ?? "http://192.168.1.108:8787/vitals"
        super.init()
        ambientTemp = UserDefaults.standard.object(forKey: "ambientTemp") as? Double
        activateWatchSession()
        prepareAudio()
        startLatestPolling()
        startWatchHealthPull()
        startLanListener()
    }

    // MARK: - 局域网直收（手表 → iPhone，一条 TCP 一行 JSON）

    /// 手机在局域网里广播一个 Bonjour 服务，手表发现后直接连过来发包。
    /// 这样只要两台设备在同一个 Wi-Fi，数据根本不用经过 Mac。
    func startLanListener() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: 8790),
              let l = try? NWListener(using: params, on: port) else {
            addLog("局域网直收端口 8790 起不来")
            return
        }
        l.service = NWListener.Service(name: "体温桥", type: "_vitalsync._tcp")
        l.newConnectionHandler = { [weak self] conn in
            HealthManager.acceptLanStatic(conn) { line in
                Task { @MainActor in self?.handleLanLine(line) }
            }
        }
        l.stateUpdateHandler = { [weak self] st in
            if case .ready = st { Task { @MainActor in self?.addLog("局域网直收已就绪（8790）") } }
        }
        l.start(queue: .main)
        lanListener = l
    }

    nonisolated private static func acceptLanStatic(_ conn: NWConnection,
                                                    onLine: @escaping @Sendable (String) -> Void) {
        conn.start(queue: .global(qos: .utility))
        var buffer = ""
        func pump() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isDone, _ in
                if let d = data, !d.isEmpty {
                    buffer += String(decoding: d, as: UTF8.self)
                    var lines = buffer.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                    if buffer.hasSuffix("\n") { buffer = "" } else if let last = lines.popLast() { buffer = last }
                    for line in lines { onLine(line) }
                }
                if isDone { conn.cancel() } else { pump() }
            }
        }
        pump()
    }

    private func handleLanLine(_ line: String) {
        guard let d = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        var msg: [String: Any] = [:]
        for k in ["hr", "spo2", "wabs", "wdev", "temp", "cough", "nose"] {
            if let n = obj[k] as? NSNumber, n.doubleValue != 0 { msg[k] = n.doubleValue }
        }
        guard !msg.isEmpty else { return }
        lanLastAt = Date()
        lanPackets += 1
        handleFromWatch(msg)
    }

    /// 局域网里 30 秒内收到过包，就不用再去 Mac 拉
    var lanFresh: Bool {
        guard let at = lanLastAt else { return false }
        return Date().timeIntervalSince(at) < 20
    }

    // MARK: - 直接向手表取数（健康库通道）

    private var healthTimer: Timer?
    /// 每 10 秒拉一次心率/血氧；腕温、心电图这种慢数据每 6 轮（一分钟）才查一次
    private var healthTickCount = 0

    /// 手表自己会把心率、血氧、心电图、睡眠腕温写进健康库。
    /// 这是 iOS 允许第三方 App 拿到手表传感器结果的唯一路子：
    /// 蓝牙直连手表读传感器，Apple 根本没开放（Watch 上也没有对外广播的 HR 服务）。
    func startWatchHealthPull() {
        healthTimer?.invalidate()
        let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pullWatchHealth() }
        }
        RunLoop.main.add(t, forMode: .common)
        healthTimer = t
    }

    func pullWatchHealth() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        var got = false
        for m in metrics {
            guard let type = m.type, let s = await latestSample(type) else { continue }
            let age = Date().timeIntervalSince(s.startDate)
            let value = s.quantity.doubleValue(for: m.unitObject) * (m.key == "spo2" ? 100 : 1)
            guard value > 0, age < 6 * 3600 else { continue }
            if m.key == "hr", age < 15 * 60, value > 25, value < 250 {
                liveHR = value
                liveHRAt = s.startDate
                got = true
            }
            upsert(Reading(key: m.key, title: m.title, unit: m.unit,
                           value: value, at: s.startDate, decimals: m.decimals))
            got = true
        }
        healthTickCount += 1
        if healthTickCount % 6 == 0 {
            await refreshWristTemperature()
            await fetchECG()
        }
        if got {
            lastHealthPull = Date()
            evalFusion()
            addLog("健康库取到手表数据")
        }
    }

    // MARK: - 从 Mac 回捞（手表直连 Mac 时，iPhone 靠这个同步）

    private var latestURL: String {
        serverURL.contains("/vitals")
            ? serverURL.replacingOccurrences(of: "/vitals", with: "/latest")
            : serverURL + "/latest"
    }

    private func startLatestPolling() {
        latestTimer?.invalidate()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pullLatestFromMac() }
        }
        RunLoop.main.add(t, forMode: .common)
        latestTimer = t
    }

    /// 除了用户填的地址，再自动试两个备用入口，省得 Mac 换个网口就全断
    private var latestCandidates: [String] {
        var list = [latestURL]
        for alt in ["http://192.168.1.108:8787/latest",
                    "http://192.168.1.117:8787/latest",
                    "http://niunudeMac-mini.local:8787/latest"] where !list.contains(alt) {
            list.append(alt)
        }
        return list
    }

    func pullLatestFromMac() async {
        // 局域网直收还在新鲜期，这条兜底路先歇着
        if lanFresh { return }
        // 带上本机名字，Mac 端才能把「只发给这台」的测试警报单独塞进来
        // iOS 16 之后 UIDevice.name 一律返回 "iPhone"，只能用 identifierForVendor 当身份
        let tag = (UserDefaults.standard.string(forKey: "devTag"))
            ?? UIDevice.current.identifierForVendor?.uuidString
            ?? "unknown"
        UserDefaults.standard.set(tag, forKey: "devTag")
        let dev = tag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var lastError = "Mac 地址不对：\(latestURL)"
        for candidate in latestCandidates {
            let urlText = candidate + (candidate.contains("?") ? "&" : "?") + "dev=\(dev)"
            guard let url = URL(string: urlText) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 2
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let ts = (obj["ts"] as? NSNumber)?.doubleValue else {
                    lastError = "Mac 回了奇怪的东西"
                    continue
                }
                let age = Date().timeIntervalSince1970 - ts
                macDataAge = age
                macOnline = true
                lastMacSync = Date()
                macError = age < 300 ? "" : "Mac 在线，但手表 \(Int(age / 60)) 分钟没发数据"
                if candidate != latestURL { addLog("自动换到备用地址 \(candidate)") }
                guard age < 300 else { return }
                var msg: [String: Any] = [:]
                for k in ["hr", "spo2", "wabs", "wdev", "temp", "cough", "nose"] {
                    if let n = obj[k] as? NSNumber, n.doubleValue != 0 { msg[k] = n.doubleValue }
                }
                guard !msg.isEmpty else { return }
                lastMacPull = Date()
                handleFromWatch(msg)
                return
            } catch {
                lastError = error.localizedDescription
            }
        }
        macOnline = false
        macError = "连不上 Mac（\(lastError)）"
    }

    var isHealthDataAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    // MARK: - 手表通道

    private func activateWatchSession() {
        guard WCSession.isSupported() else {
            addLog("这台设备不支持手表通道")
            return
        }
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    func pingWatch() {
        guard WCSession.default.activationState == .activated else { return }
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(["cmd": "ping"], replyHandler: nil, errorHandler: nil)
        }
    }

    func remoteStartWatch() { send(cmd: "start") }
    func remoteStopWatch() { send(cmd: "stop") }

    private func send(cmd: String) {
        guard WCSession.default.activationState == .activated else {
            addLog("手表通道还没激活")
            return
        }
        let s = WCSession.default
        if s.isReachable {
            s.sendMessage(["cmd": cmd], replyHandler: nil) { [weak self] err in
                Task { @MainActor in self?.addLog("指挥手表失败：\(err.localizedDescription)") }
            }
        } else {
            s.transferUserInfo(["cmd": cmd])
            addLog("手表不在线，指令已排队")
        }
    }

    private func handleFromWatch(_ msg: [String: Any]) {
        if let hr = msg["hr"] as? Double, hr > 0 {
            liveHR = hr
            liveHRAt = Date()
            watchSentCount += 1
            upsert(Reading(key: "hr", title: "心率", unit: "bpm",
                           value: hr, at: Date(), decimals: 0))
            evalFusion()
            if running { pushSoon() }
        }
        if let w = msg["wdev"] as? Double {
            wristDev = w
            if let wa = msg["wabs"] as? Double { wristAbsTemp = wa }
            evalFusion()
        }
        if let c = msg["cough"] as? Double { coughCount = Int(c) }
        if let n = msg["nose"] as? Double { noseCount = Int(n) }
        if let e = msg["evt"] as? String, !e.isEmpty {
            lastSoundKind = e
            lastSoundAt = Date()
        }
        if let t = msg["temp"] as? Double, t >= 30, t <= 45 {
            upsert(Reading(key: "temp", title: "体温", unit: "°C",
                           value: t, at: Date(), decimals: 1))
            evalFusion()
            if running { pushSoon() }
        }
        if let sp = msg["spo2"] as? Double, sp > 0 {
            upsert(Reading(key: "spo2", title: "血氧", unit: "%",
                           value: sp, at: Date(), decimals: 0))
            if running { pushSoon() }
        }
    }

    private func pushSoon() {
        if let d = pushDebounce, Date().timeIntervalSince(d) < 4 { return }
        pushDebounce = Date()
        Task { await gatherAndPush(force: true) }
    }

    // MARK: - 授权

    func requestAuthorization() async {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.addLog(granted ? "通知已授权（锁屏也能响）" : "通知没授权，锁屏就只剩声音") }
        }
        if #available(iOS 26.0, *) {
            Task { @MainActor in
                do {
                    let st = try await AlarmManager.shared.requestAuthorization()
                    addLog(st == .authorized ? "系统闹钟已授权（静音也能叫）" : "系统闹钟没授权，夜里可能叫不醒")
                } catch {
                    addLog("闹钟授权失败：\(error.localizedDescription)")
                }
            }
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            addLog("这台设备不支持健康数据")
            return
        }
        var types = Set<HKObjectType>()
        for m in metrics {
            if let t = m.type { types.insert(t) }
        }
        if let wrist = HKObjectType.quantityType(forIdentifier: .appleSleepingWristTemperature) {
            types.insert(wrist)
        }
        types.insert(HKObjectType.electrocardiogramType())
        do {
            try await store.requestAuthorization(toShare: [], read: types)
            let status = store.authorizationStatus(for: HKObjectType.quantityType(forIdentifier: .heartRate)!)
            authorized = status != .notDetermined
            addLog(authorized ? "健康数据已授权" : "还没授权，请在设置里打开")
            startObservers()
            await fetchECG()
            await pullWatchHealth()
        } catch {
            addLog("授权失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 自动捕捉「手动测的那一次」

    /// 手表上手动测血氧、做心电图、量心率，都会写进健康库；这里挂观察者，一有新样本就抓
    private func startObservers() {
        let types: [HKSampleType?] = [
            HKQuantityType.quantityType(forIdentifier: .oxygenSaturation),
            HKQuantityType.quantityType(forIdentifier: .heartRate),
            HKObjectType.electrocardiogramType()
        ]
        for t in types {
            guard let type = t else { continue }
            let q = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, error in
                Task { @MainActor in
                    guard let self else { completion(); return }
                    if error == nil {
                        await self.onNewSample(type)
                    }
                    completion()
                }
            }
            store.execute(q)
            store.enableBackgroundDelivery(for: type, frequency: .immediate) { _, _ in }
        }
        addLog("已开始捕捉手表上的手动测量")
    }

    private func onNewSample(_ type: HKSampleType) async {
        if type == HKObjectType.electrocardiogramType() {
            await fetchECG()
        } else if let q = type as? HKQuantityType, let s = await latestSample(q) {
            // 只有刚测的才算「手动那一次」，历史同步过来的不算
            if Date().timeIntervalSince(s.startDate) < 180 {
                lastManualAt = s.startDate
                let name = q.identifier.contains("Oxygen") ? "血氧" : "心率"
                addLog("捕捉到手动的\(name)")
            }
        }
        await gatherAndPush(force: false)
        // 刚测完的东西拿着最有意义，3 分钟内直接触发一次双端分析
        if let d = lastManualAt, Date().timeIntervalSince(d) < 180 {
            addLog("开始双端分析")
            await analyzeNow()
        }
    }

    private var lastManualAt: Date?

    /// 心电图：只取系统给的自动判读 + 那次平均心率，不读波形
    private func fetchECG() async {
        let type = HKObjectType.electrocardiogramType()
        let sample: HKElectrocardiogram? = await withCheckedContinuation { cont in
            let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
            let q = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                  sortDescriptors: sort) { _, samples, _ in
                cont.resume(returning: samples?.first as? HKElectrocardiogram)
            }
            store.execute(q)
        }
        guard let s = sample else { return }
        ecgAt = s.startDate
        ecgBPM = s.averageHeartRate?.doubleValue(for: HKUnit(from: "count/min"))
        ecgClass = Self.text(for: s.classification)
        ecgHz = s.samplingFrequency?.doubleValue(for: HKUnit.hertz()) ?? 0
        lastManualAt = s.startDate
        addLog("心电图：\(ecgClass ?? "未知") · \(Int(ecgBPM ?? 0)) bpm")
        evalFusion()

        // 波形要单独一条查询，逐点取电压；取完降采样再给 Mac
        let wave = await waveform(for: s)
        ecgWave = wave
        if !wave.isEmpty { addLog("心电图波形 \(wave.count) 点") }
        await pushECG(s)
    }

    /// 读一次心电图的电压曲线：512Hz、30 秒能有一万多点，这里压到 300 点够看形状
    private func waveform(for s: HKElectrocardiogram) async -> [Double] {
        final class Box { var values: [Double] = []; var done = false }
        let box = Box()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let q = HKElectrocardiogramQuery(s) { _, result in
                switch result {
                case .measurement(let m):
                    if let qs = m.quantity as? HKQuantitySample {
                        box.values.append(qs.quantity.doubleValue(for: HKUnit.voltUnit(with: .milli)))
                    }
                case .done:
                    if !box.done { box.done = true; cont.resume() }
                case .error:
                    if !box.done { box.done = true; cont.resume() }
                @unknown default:
                    if !box.done { box.done = true; cont.resume() }
                }
            }
            store.execute(q)
        }
        let raw = box.values
        guard raw.count > 300 else { return raw }
        // 每桶取绝对值最大的那个点，QRS 尖峰不会被平均掉
        let buckets = 300
        let size = Double(raw.count) / Double(buckets)
        var out: [Double] = []
        out.reserveCapacity(buckets)
        for b in 0..<buckets {
            let lo = Int(Double(b) * size)
            let hi = min(raw.count, max(lo + 1, Int(Double(b + 1) * size)))
            var pick = raw[lo]
            for i in lo..<hi where abs(raw[i]) > abs(pick) { pick = raw[i] }
            out.append((pick * 1000).rounded() / 1000)
        }
        return out
    }

    /// 把这次心电图转给 Mac，Mac 和手表都能看
    private func pushECG(_ s: HKElectrocardiogram) async {
        if let last = lastECGPushedAt, abs(last.timeIntervalSince(s.startDate)) < 5 { return }
        guard !ecgWave.isEmpty else { return }
        let base = serverURL.replacingOccurrences(of: "/vitals", with: "/ecg")
        guard let url = URL(string: base) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        let body: [String: Any] = [
            "at": s.startDate.timeIntervalSince1970,
            "cls": ecgClass ?? "未判读",
            "hr": ecgBPM ?? 0,
            "hz": ecgHz,
            "mv": ecgWave
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        req.httpBody = data
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                lastECGPushedAt = s.startDate
                addLog("心电图已同步给 Mac")
            }
        } catch {
            addLog("心电图没发出去：\(error.localizedDescription)")
        }
    }

    private static func text(for c: HKElectrocardiogram.Classification) -> String {
        switch c {
        case .sinusRhythm: return "窦性心律"
        case .atrialFibrillation: return "房颤"
        case .inconclusiveLowHeartRate: return "无法判读（心率偏低）"
        case .inconclusiveHighHeartRate: return "无法判读（心率偏高）"
        case .inconclusivePoorReading: return "无法判读（信号差）"
        case .inconclusiveOther: return "无法判读"
        case .notSet: return "未判读"
        @unknown default: return "未知"
        }
    }

    // MARK: - 双端分析

    private var analyzeURL: String {
        serverURL.replacingOccurrences(of: "/vitals", with: "/analyze")
    }

    func analyzeNow() async {
        guard !analyzing else { return }
        analyzing = true
        defer { analyzing = false }

        let temp = readings.first(where: { $0.key == "temp" })?.value
        let hr = watchHROrNil() ?? readings.first(where: { $0.key == "hr" })?.value
        let spo2 = readings.first(where: { $0.key == "spo2" })?.value

        // 第一遍：手机自己算，不等网络
        let local = LocalReader.read(temp: temp, hr: hr, spo2: spo2,
                                     ecg: ecgClass, fusion: fusion)
        localAI = local.text
        aiAt = Date()

        // 第二遍：交给 Mac 上的本机模型
        guard let url = URL(string: analyzeURL) else { return }
        var payload: [String: String] = [:]
        if let t = temp { payload["temp"] = String(format: "%.1f", t) }
        if let h = hr { payload["hr"] = String(format: "%.0f", h) }
        if let s = spo2 { payload["spo2"] = String(format: "%.0f", s) }
        if let w = wristDev { payload["wtemp"] = String(format: "%.1f", w) }
        if let e = ecgClass { payload["ecg"] = e }
        if let b = ecgBPM { payload["ecgbpm"] = String(format: "%.0f", b) }
        guard !payload.isEmpty else {
            addLog("没有数据可分析")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 75
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await URLSession.shared.data(for: request)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                addLog("Mac 分析接口回了 \((resp as? HTTPURLResponse)?.statusCode ?? -1)")
                return
            }
            if let a = try? JSONDecoder().decode(AIAnalysis.self, from: data) {
                macAI = a
                addLog("Mac 分析回来了：\(a.verdict)")
            }
        } catch {
            addLog("Mac 分析失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 开始 / 停止

    func start() {
        guard !running else { return }
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        startKeepAlive()
        installAudioWatchdogs()
        renewBackgroundTask()
        addLog("开始守夜，每 \(Int(interval)) 秒往 Mac 送一次")
        tick()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        send(cmd: "start")
    }

    func stop() {
        running = false
        timer?.invalidate()
        timer = nil
        stopAlarm()
        stopKeepAlive()
        endBackgroundTask()
        UIApplication.shared.isIdleTimerDisabled = false
        send(cmd: "stop")
        addLog("已停止")
    }

    private func tick() {
        Task { await gatherAndPush(force: false) }
    }

    // MARK: - 采集 + 推送

    private func gatherAndPush(force: Bool) async {
        var payload: [String: String] = [:]

        for m in metrics {
            guard let type = m.type else { continue }
            if m.key == "hr", let hr = watchHROrNil() {
                payload["hr"] = String(format: "%.0f", hr)
                continue
            }
            if let s = await latestSample(type) {
                let value = s.quantity.doubleValue(for: m.unitObject) * (m.key == "spo2" ? 100 : 1)
                upsert(Reading(key: m.key, title: m.title, unit: m.unit,
                               value: value, at: s.startDate, decimals: m.decimals))
                if lastSent[m.key] == nil || s.startDate > lastSent[m.key]! {
                    payload[m.key] = String(format: "%.\(m.decimals)f", value)
                    lastSent[m.key] = s.startDate
                }
            }
        }

        await refreshWristTemperature()

        if let wa = wristAbsTemp {
            payload["wtemp"] = String(format: "%.1f", wa)
        }

        guard !payload.isEmpty else {
            if force { addLog("这轮没新样本") }
            return
        }
        await push(payload)
    }

    private func watchHROrNil() -> Double? {
        guard liveHR > 0, let at = liveHRAt, Date().timeIntervalSince(at) < 120 else { return nil }
        return liveHR
    }

    private func latestSample(_ type: HKQuantityType) async -> HKQuantitySample? {
        await withCheckedContinuation { (cont: CheckedContinuation<HKQuantitySample?, Never>) in
            let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                      sortDescriptors: sort) { _, samples, _ in
                cont.resume(returning: samples?.first as? HKQuantitySample)
            }
            store.execute(query)
        }
    }

    /// 手腕皮温：只在睡眠里有样本，一晚一个，所以只能算「相对今晚基线」的偏差
    private func refreshWristTemperature() async {
        guard let type = HKQuantityType.quantityType(forIdentifier: .appleSleepingWristTemperature) else { return }
        let since = Date().addingTimeInterval(-14 * 3600)
        let samples: [HKQuantitySample] = await withCheckedContinuation { cont in
            let p = HKQuery.predicateForSamples(withStart: since, end: nil, options: .strictStartDate)
            let q = HKSampleQuery(sampleType: type, predicate: p, limit: 20,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, ss, _ in
                cont.resume(returning: (ss as? [HKQuantitySample]) ?? [])
            }
            store.execute(q)
        }
        guard let last = samples.last else { return }
        let values = samples.map { $0.quantity.doubleValue(for: .degreeCelsius()) }
        let base = Fusion.median(values)
        let abs = last.quantity.doubleValue(for: .degreeCelsius())
        wristAbsTemp = abs
        wristDev = values.count >= 2 ? abs - base : 0
        if lastWristSampleDate != last.startDate {
            lastWristSampleDate = last.startDate
            addLog(String(format: "手腕皮温 %.1f℃（基线 %.1f）", abs, base))
        }
        evalFusion()
    }

    private func push(_ payload: [String: String]) async {
        guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespaces)) else {
            addLog("地址格式不对")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                sentCount += 1
                lastPush = Date()
            } else {
                addLog("Mac 回了 \((response as? HTTPURLResponse)?.statusCode ?? -1)")
            }
        } catch {
            addLog("送不出去：\(error.localizedDescription)")
        }
    }

    // MARK: - 判定

    func setReading(_ v: Double) {
        upsert(Reading(key: "temp", title: "体温", unit: "°C", value: v, at: Date(), decimals: 1))
        evalFusion()
        Task { await push(["temp": String(format: "%.1f", v)]) }
    }

    func setAmbient(_ v: Double) {
        ambientTemp = v
        Task { await push(["amb": String(format: "%.1f", v)]) }
    }

    func evalFusion() {
        let reading = readings.first(where: { $0.key == "temp" })?.value
        let hrNow = watchHROrNil() ?? readings.first(where: { $0.key == "hr" })?.value ?? 0
        let hrBase = baselineHR()

        var ambientDev: Double?
        if let a = ambientTemp, a > 0 { ambientDev = a - 24 }   // 卧室 24℃ 当参照

        let r = Fusion.judge(FusionInput(reading: reading,
                                         wristDev: wristDev,
                                         ambientDev: ambientDev,
                                         hrNow: hrNow,
                                         hrBase: hrBase))
        fusion = r

        // 读数本身到了高热/过低线就直接报，不让融合模型把它压下去
        let hardHigh = (reading ?? 0) >= 38.5
        let hardLow = (reading ?? 99) <= 35.5
        // 心率和血氧是硬指标：够数就报，不参与体温那套推测
        let hrFast = hrNow >= 130
        let hrSlow = hrNow > 0 && hrNow < 45
        let spo2Low = (readings.first(where: { $0.key == "spo2" })?.value ?? 99) <= 90
        let shouldAlarm = (r.verdict.level == 2 || hardHigh || hardLow || hrFast || hrSlow || spo2Low) && !alarmMuted
        if shouldAlarm && !alerting {
            startAlarm()
        } else if !shouldAlarm && alerting {
            stopAlarm()
        }
    }

    private func baselineHR() -> Double {
        let hrs = readings.filter { $0.key == "hr" && Date().timeIntervalSince($0.at) < 3 * 3600 }.map(\.value)
        guard hrs.count >= 5 else { return 0 }
        let sorted = hrs.sorted()
        let n = max(3, Int(Double(sorted.count) * 0.3))
        return Fusion.median(Array(sorted.prefix(n)))
    }

    // MARK: - 报警（温和鸣叫 + 震动 + 通知手表）

    private func prepareAudio() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
        } catch {
            addLog("音频通道没打开：\(error.localizedDescription)")
        }
        // 三全音偏软的木琴音，两下，循环
        if let data = Tone.wav(notes: [(523.25, 0.30), (659.25, 0.45)], gain: 0.5) {
            chime = try? AVAudioPlayer(data: data)
            chime?.numberOfLoops = -1
            chime?.volume = 1.0
            chime?.prepareToPlay()
        }
    }

    /// 走系统闹钟（AlarmKit）：锁屏、静音、App 被挂起都照响，这是夜里唯一靠谱的一条路
    private func startSystemAlarm() {
        guard #available(iOS 26.0, *) else { return }
        Task { @MainActor in
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                guard state == .authorized else {
                    addLog("系统闹钟权限没开，退回普通响声")
                    return
                }
                // 已经有一个在响就先撤掉，避免叠在一起
                if let old = alarmKitID { try? AlarmManager.shared.stop(id: old) }
                let stop = AlarmButton(text: "知道了", textColor: .white, systemImageName: "xmark")
                let attrs = AlarmAttributes<VitalAlarmMeta>(
                    presentation: AlarmPresentation(alert: .init(title: "夜间守护：指标越线", stopButton: stop)),
                    metadata: VitalAlarmMeta(),
                    tintColor: .red)
                let cfg = AlarmManager.AlarmConfiguration.alarm(
                    schedule: .fixed(Date().addingTimeInterval(2)),
                    attributes: attrs)
                let id = UUID()
                _ = try await AlarmManager.shared.schedule(id: id, configuration: cfg)
                alarmKitID = id
                addLog("已排系统闹钟（锁屏/静音都会响）")
            } catch {
                addLog("系统闹钟没排上：\(error.localizedDescription)")
            }
        }
    }

    private func stopSystemAlarm() {
        guard #available(iOS 26.0, *) else { return }
        guard let id = alarmKitID else { return }
        alarmKitID = nil
        try? AlarmManager.shared.stop(id: id)
        try? AlarmManager.shared.cancel(id: id)
    }

    private func startAlarm() {
        alerting = true
        prepareAudio()
        alarmFiredCount += 1
        addLog("⚠️ 判定越线，开始报警")
        startSystemAlarm()
        postLockScreenAlert()
        if !alarmMuted {
            chime?.currentTime = 0
            chime?.play()
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            vibrateTimer?.invalidate()
            let t = Timer(timeInterval: 3, repeats: true) { _ in
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
            RunLoop.main.add(t, forMode: .common)
            vibrateTimer = t
        }
        if WCSession.default.activationState == .activated {
            WCSession.default.sendMessage(["alert": 1], replyHandler: nil, errorHandler: nil)
        }
    }

    private func stopAlarm() {
        alerting = false
        stopSystemAlarm()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["vital-alarm"])
        chime?.stop()
        vibrateTimer?.invalidate()
        vibrateTimer = nil
        if WCSession.default.activationState == .activated {
            WCSession.default.sendMessage(["alert": 0], replyHandler: nil, errorHandler: nil)
        }
    }

    func toggleMute() {
        alarmMuted.toggle()
        if alarmMuted {
            chime?.stop()
            vibrateTimer?.invalidate()
            vibrateTimer = nil
        } else if alerting {
            startAlarm()
        }
    }

    // MARK: 后台保活加固

    /// 音频被来电/其他 App 抢走，或者被系统降级时，自己把通道抢回来
    private func installAudioWatchdogs() {
        guard !audioWatchInstalled else { return }
        audioWatchInstalled = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            Task { @MainActor in self.rearmAudio() }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rearmAudio() }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rearmAudio() }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.rearmAudio()
                self?.renewBackgroundTask()
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rearmAudio() }
        }
    }

    /// 重新激活音频会话，把几乎无声的循环和正在响的警报接上
    private func rearmAudio() {
        guard running else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
        try? session.setActive(true)
        keepAlive?.play()
        if alerting, !alarmMuted { chime?.play() }
        addLog("后台通道重新接上")
    }

    /// 每 20 秒续一次后台任务，防止音频通道万一断掉时 App 直接被挂起
    private func renewBackgroundTask() {
        guard running else { return }
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "守夜保活") { [weak self] in
            Task { @MainActor in
                self?.renewBackgroundTask()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.renewBackgroundTask()
                self.keepAlive?.play()
            }
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    /// 锁屏 / App 被挂在后台时，靠这条通知把声音和横幅送到屏幕上
    private func postLockScreenAlert() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: (0..<6).map { "vital-alarm-\($0)" })
        // 连排 6 条，间隔 7 秒：万一 App 刚触发报警就被系统挂起，后面几条由系统自己发
        for i in 0..<6 {
            let content = UNMutableNotificationContent()
            content.title = "夜间守护：指标越线"
            content.body = alarmBody()
            content.sound = .default
            content.interruptionLevel = .active
            if i > 0 { content.badge = 1 }
            let req = UNNotificationRequest(
                identifier: "vital-alarm-\(i)",
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(i) * 7 + 0.1, repeats: false))
            center.add(req)
        }
    }

    private func alarmBody() -> String {
        var parts: [String] = []
        if let t = readings.first(where: { $0.key == "temp" })?.value { parts.append(String(format: "体温 %.1f℃", t)) }
        if let h = readings.first(where: { $0.key == "hr" })?.value { parts.append(String(format: "心率 %.0f", h)) }
        if let o = readings.first(where: { $0.key == "spo2" })?.value { parts.append(String(format: "血氧 %.0f%%", o)) }
        return parts.isEmpty ? "快看看读数" : parts.joined(separator: " · ")
    }

    /// 手动试一次警示：响 4 秒、震 3 下
    func testAlert() {
        prepareAudio()
        rearmAudio()
        chime?.currentTime = 0
        chime?.play()
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        for i in 1...2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i)) {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.alerting != true { self?.chime?.stop(); self?.keepAlive?.play() }
        }
        addLog("试警示：木琴音 + 震动")
    }

    // 后台保活：几乎无声的循环，配合 Info.plist 的 audio 后台模式
    private func startKeepAlive() {
        if let k = keepAlive { k.play(); return }
        if let data = Tone.wav(notes: [(80, 0.9)], gain: 0.0006) {
            keepAlive = try? AVAudioPlayer(data: data)
            keepAlive?.numberOfLoops = -1
            keepAlive?.volume = 0.02
            keepAlive?.play()
        }
    }

    private func stopKeepAlive() {
        keepAlive?.stop()
        keepAlive = nil
    }

    private func upsert(_ r: Reading) {
        if let i = readings.firstIndex(where: { $0.key == r.key }) {
            readings[i] = r
        } else {
            readings.append(r)
        }
    }

    func addLog(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        log.insert("\(f.string(from: Date()))  \(text)", at: 0)
        if log.count > 80 { log.removeLast(log.count - 80) }
    }
}

// MARK: - 手表通道代理

extension HealthManager: WCSessionDelegate {

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let ok = activationState == .activated
        let msg = error?.localizedDescription
        let reachable = session.isReachable
        Task { @MainActor in
            self.watchReachable = reachable
            if let msg { self.addLog("手表通道：\(msg)") }
            else { self.addLog(ok ? "手表通道已就绪" : "手表通道未激活") }
            if ok && reachable { self.pingWatch() }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) { }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.watchReachable = reachable
            self.addLog(reachable ? "手表上线了" : "手表离线")
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.handleFromWatch(message) }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            self.handleFromWatch(message)
            replyHandler(["ok": 1])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in self.handleFromWatch(userInfo) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.handleFromWatch(applicationContext) }
    }
}

// MARK: - 生成温和提示音（不依赖任何音频素材）

enum Tone {
    static func wav(notes: [(Double, Double)], gain: Double, sampleRate: Double = 44100) -> Data? {
        var samples: [Int16] = []
        for (freq, dur) in notes {
            let n = Int(dur * sampleRate)
            let fade = max(1, Int(0.04 * sampleRate))
            for i in 0..<n {
                let t = Double(i) / sampleRate
                var amp = gain
                if i < fade { amp *= Double(i) / Double(fade) }
                if i > n - fade { amp *= Double(n - i) / Double(fade) }
                let v = sin(2 * .pi * freq * t) + 0.25 * sin(4 * .pi * freq * t)
                let clamped = max(-1.0, min(1.0, v * amp))
                samples.append(Int16(clamped * 32767))
            }
        }
        guard !samples.isEmpty else { return nil }

        var data = Data()
        let byteRate = UInt32(sampleRate) * 2
        let dataSize = UInt32(samples.count * 2)
        func put(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func put32(_ v: UInt32) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func put16(_ v: UInt16) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }

        put("RIFF"); put32(36 + dataSize); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1)
        put32(UInt32(sampleRate)); put32(byteRate); put16(2); put16(16)
        put("data"); put32(dataSize)
        for s in samples { put16(UInt16(bitPattern: s)) }
        return data
    }
}
