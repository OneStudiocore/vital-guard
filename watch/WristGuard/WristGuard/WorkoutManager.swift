import Foundation
import Network
import HealthKit
import WatchKit
import WatchConnectivity
import AVFoundation
import Combine

@MainActor
final class WorkoutManager: NSObject, ObservableObject {

    @Published var heartRate: Double = 0
    @Published var spo2: Double = 0
    @Published var peakHR: Double = 0
    @Published var running = false
    @Published var alerting = false
    @Published var alertFromPhone = false
    @Published var statusText = "未开始"
    @Published var elapsed: TimeInterval = 0
    @Published var beatCount = 0

    // 手表负责发：计数与最近发送时间
    @Published var sentCount = 0
    @Published var lastSentAt: Date?
    @Published var phoneReachable = false
    @Published var wristDev: Double?
    @Published var wristAbs: Double?
    @Published var channelState = "未激活"
    @Published var droppedCount = 0
    @Published var macOkCount = 0
    @Published var macAt: Date?

    // 声音计数：只听电平，不存录音、不上传音频
    @Published var coughCount = 0
    @Published var noseCount = 0
    @Published var lastSoundAt: Date?
    @Published var lastSoundKind = ""
    @Published var micListening = false
    @Published var micNote = "还没开"
    /// Mac 地址候选：先打 IP，打不通再试 .local 主机名（IP 变了也能找到）
    // 手机在局域网里开的直收口，用 Bonjour 找得到就直接连它
    // 心电图：手表的健康库不开放心电图读取，所以这里显示的是手机读出来、经 Mac 转过来的那份
    @Published var ecgCls: String = ""
    @Published var ecgHR: Double = 0
    @Published var ecgAt: Date?
    @Published var ecgWave: [Double] = []
    @Published var ecgNote: String = "还没收到"

    @Published var lanFound = false
    @Published var lanOkCount = 0
    private var lanBrowser: NWBrowser?
    private var lanEndpoint: NWEndpoint?

    let macCandidates = ["http://192.168.1.108:8787",
                         "http://niuniudeMac-mini.local:8787"]
    private var macIndex = 0
    private var pending: [[String: Any]] = []

    // 阈值：发烧时心率本来就快，别设太敏感
    let hrHigh: Double = 130
    let hrLow: Double = 45
    let hrWarn: Double = 110

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var uiTimer: Timer?
    private var spo2Timer: Timer?
    private var wristTimer: Timer?
    private var alertTimer: Timer?
    private var beeper: AVAudioPlayer?
    private var kaTimer: Timer?
    private var startedAt: Date?
    private var lastHRSentAt: Date?
    private var lastWristSampleDate: Date?

    override init() {
        super.init()
        activateSession()
    }

    // MARK: 与 iPhone 的通道

    private func activateSession() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    private func sendToPhone(_ payload: [String: Any]) {
        // 主通道：直接 HTTP 打给 Mac（手表和 Mac 同一 Wi-Fi），不依赖手机中转
        postToMac(payload)
        sendToPhoneLan(payload)
        let s = WCSession.default
        guard s.activationState == .activated else {
            // 通道还没热起来：先存着，激活后补发，别静默丢掉
            droppedCount += 1
            pending.append(payload)
            if pending.count > 120 { pending.removeFirst() }
            return
        }
        deliver(payload)
        sentCount += 1
        lastSentAt = Date()
    }

    private func deliver(_ payload: [String: Any]) {
        let s = WCSession.default
        if s.isReachable {
            s.sendMessage(payload, replyHandler: nil) { _ in }
        } else {
            s.transferUserInfo(payload)
        }
    }

    private func flushPending() {
        guard WCSession.default.activationState == .activated, !pending.isEmpty else { return }
        let items = pending
        pending.removeAll()
        for p in items { deliver(p) }
        sentCount += items.count
        lastSentAt = Date()
    }

    // MARK: - 局域网直发手机（iPhone 在同一个 Wi-Fi 时效果最好）

    func startLanSearch() {
        guard lanBrowser == nil else { return }
        let params = NWParameters.tcp
        let b = NWBrowser(for: .bonjour(type: "_vitalsync._tcp", domain: nil), using: params)
        b.browseResultsChangedHandler = { results, _ in
            Task { @MainActor in
                self.lanEndpoint = results.first?.endpoint
                self.lanFound = self.lanEndpoint != nil
            }
        }
        b.start(queue: .main)
        lanBrowser = b
    }

    private func sendToPhoneLan(_ payload: [String: Any]) {
        guard let ep = lanEndpoint,
              var line = String(data: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(), encoding: .utf8) else { return }
        line += "\n"
        let conn = NWConnection(to: ep, using: .tcp)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: Data(line.utf8), completion: .contentProcessed { _ in conn.cancel() })
            case .failed, .cancelled:
                conn.cancel()
            default:
                break
            }
        }
        conn.start(queue: .global(qos: .utility))
        Task { @MainActor in self.lanOkCount += 1 }
    }

    private var ecgTimer: Timer?

    /// 每 30 秒问一次 Mac：最近有没有新心电图
    func startECGPolling() {
        guard ecgTimer == nil else { return }
        fetchECG()
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.fetchECG() }
        }
        RunLoop.main.add(t, forMode: .common)
        ecgTimer = t
    }

    private func fetchECG() {
        guard let url = URL(string: macCandidates[macIndex] + "/ecg") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let ok = (obj["ok"] as? Bool) ?? false
            guard ok else {
                Task { @MainActor in if self.ecgCls.isEmpty { self.ecgNote = "还没收到" } }
                return
            }
            let cls = (obj["cls"] as? String) ?? "未判读"
            let hr = (obj["hr"] as? Double) ?? 0
            let at = (obj["at"] as? Double) ?? 0
            let mv = ((obj["mv"] as? [NSNumber]) ?? []).map { $0.doubleValue }
            Task { @MainActor in
                self.ecgCls = cls
                self.ecgHR = hr
                self.ecgAt = Date(timeIntervalSince1970: at)
                self.ecgWave = mv
                self.ecgNote = ""
            }
        }.resume()
    }

    // MARK: - 直连 Mac（主通道）

    private func postToMac(_ payload: [String: Any]) {
        guard let url = URL(string: macCandidates[macIndex] + "/vitals") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 5
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            guard let code = (resp as? HTTPURLResponse)?.statusCode, code == 200 else {
                Task { @MainActor in
                    self.macIndex = (self.macIndex + 1) % self.macCandidates.count
                }
                return
            }
            Task { @MainActor in
                self.macOkCount += 1
                self.macAt = Date()
            }
        }.resume()
    }

    // MARK: 授权

    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else {
            statusText = "这台手表不支持健康数据"
            return false
        }
        let read: Set<HKObjectType> = [
            HKQuantityType.quantityType(forIdentifier: .heartRate)!,
            HKQuantityType.quantityType(forIdentifier: .oxygenSaturation)!,
            HKQuantityType.quantityType(forIdentifier: .appleSleepingWristTemperature)!
        ]
        let share: Set<HKSampleType> = [HKObjectType.workoutType()]
        do {
            try await store.requestAuthorization(toShare: share, read: read)
            return true
        } catch {
            statusText = "授权失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: 开始 / 停止

    func start() {
        guard !running else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = .other
        config.locationType = .indoor

        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b

            let now = Date()
            startedAt = now
            s.startActivity(with: now)
            b.beginCollection(withStart: now) { _, _ in }
            running = true
            statusText = "守夜中"
            startTimers()
            startLanSearch()
            startListening()
            // 立刻打一包，让手机马上知道手表活着
            sendToPhone(["boot": 1, "hr": 0, "t": Date().timeIntervalSince1970])
        } catch {
            statusText = "开不起来：\(error.localizedDescription)"
        }
    }

    func stop() {
        guard running else { return }
        running = false
        alerting = false
        statusText = "已停止"
        uiTimer?.invalidate(); spo2Timer?.invalidate()
        wristTimer?.invalidate(); alertTimer?.invalidate()
        kaTimer?.invalidate()
        uiTimer = nil; spo2Timer = nil; wristTimer = nil; alertTimer = nil; kaTimer = nil
        stopListening()
        session?.end()
        builder?.endCollection(withEnd: Date()) { [weak self] _, _ in
            self?.builder?.finishWorkout { _, _ in }
        }
    }

    // MARK: - 麦克风听咳嗽 / 擤鼻涕（只算次数）

    private var recorder: AVAudioRecorder?
    private var levelTimer: Timer?
    private var beepRestoreTask: Task<Void, Never>?
    private var floorDB: Double = -55
    private var eventStart: Date?
    private var eventPeakDB: Double = -80
    private var lastEventEnd: Date?
    private var quietSince: Date?

    func startListening() {
        guard recorder == nil else { return }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 8000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.min.rawValue
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("listening.m4a")
        do {
            let audio = AVAudioSession.sharedInstance()
            // 从播放切回录音前先收干净，别让上一次的播放会话卡着硬件
            beepRestoreTask?.cancel(); beepRestoreTask = nil
            beeper?.stop()
            try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
            // 录音类别不能用 duckOthers（那是播放类别的选项），带着会整条 setCategory 失败，
            // 后面一切的「没声音」都是从这里开始的
            try audio.setCategory(.record, mode: .measurement, options: [])
            try audio.setActive(true)
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else {
                micNote = "录音没起来（可能权限没给）"
                return
            }
            recorder = r
            micListening = true
            micNote = "在听"
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.sampleLevel() }
            }
            RunLoop.main.add(t, forMode: .common)
            levelTimer = t
        } catch {
            micNote = "麦克风打不开：\(error.localizedDescription)"
            micListening = false
        }
    }

    func stopListening() {
        levelTimer?.invalidate(); levelTimer = nil
        beepRestoreTask?.cancel(); beepRestoreTask = nil
        recorder?.stop()
        recorder = nil
        micListening = false
        micNote = "已停"
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// 用音量电平变化判事件：短促一下＝咳嗽，拖长的摩擦声＝擤鼻涕。
    /// 这是启发式，只能给个大概次数，不能当医学记录。
    private func sampleLevel() {
        guard let r = recorder else { return }
        r.updateMeters()
        let db = Double(r.averagePower(forChannel: 0))
        let now = Date()
        // 噪声地板：慢慢跟住环境
        if db < floorDB { floorDB = floorDB * 0.9 + db * 0.1 }
        else { floorDB = floorDB * 0.995 + db * 0.005 }

        let threshold = max(floorDB + 12, -42)
        if db > threshold {
            if eventStart == nil {
                guard lastEventEnd == nil || now.timeIntervalSince(lastEventEnd!) > 1.2 else { return }
                eventStart = now
                eventPeakDB = db
            } else {
                eventPeakDB = max(eventPeakDB, db)
            }
            quietSince = nil
        } else if eventStart != nil {
            if quietSince == nil { quietSince = now }
            if let q = quietSince, now.timeIntervalSince(q) > 0.35 {
                finishEvent(at: now)
            }
        }
    }

    private func finishEvent(at now: Date) {
        guard let start = eventStart else { return }
        let dur = now.timeIntervalSince(start) - 0.35
        eventStart = nil
        quietSince = nil
        lastEventEnd = now
        guard eventPeakDB > -38 else { return }
        if dur < 0.7 {
            coughCount += 1
            lastSoundKind = "咳嗽"
        } else {
            noseCount += 1
            lastSoundKind = "擤鼻涕"
        }
        lastSoundAt = now
        sendToPhone(["cough": coughCount, "nose": noseCount,
                     "evt": lastSoundKind, "hr": heartRate,
                     "t": now.timeIntervalSince1970])
    }

    private func startTimers() {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let s = self.startedAt else { return }
                self.elapsed = Date().timeIntervalSince(s)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        uiTimer = t

        let st = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.fetchSpo2() }
        }
        RunLoop.main.add(st, forMode: .common)
        spo2Timer = st

        let wt = Timer(timeInterval: 90, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.fetchWristTemp() }
        }
        RunLoop.main.add(wt, forMode: .common)
        wristTimer = wt

        // 30 秒一次心跳包：哪怕心率没变化也发，手机端才能保证「30 秒一刷」
        let ka = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.sendToPhone(["ka": 1, "hr": self.heartRate,
                                  "spo2": self.spo2, "t": Date().timeIntervalSince1970])
            }
        }
        RunLoop.main.add(ka, forMode: .common)
        kaTimer = ka

        Task {
            await fetchSpo2()
            await fetchWristTemp()
        }
    }

    private func fetchSpo2() async {
        guard let type = HKQuantityType.quantityType(forIdentifier: .oxygenSaturation) else { return }
        let sample: HKQuantitySample? = await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: nil, limit: 1,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]) { _, samples, _ in
                cont.resume(returning: samples?.first as? HKQuantitySample)
            }
            store.execute(q)
        }
        guard let sample, Date().timeIntervalSince(sample.startDate) < 6 * 3600 else { return }
        let v = sample.quantity.doubleValue(for: .percent()) * 100
        spo2 = v
        sendToPhone(["spo2": v, "t": Date().timeIntervalSince1970])
    }

    /// 手腕皮温：苹果只在睡眠中采，一晚一个值，手表这端把绝对值 + 相对基线偏差一起发给手机
    private func fetchWristTemp() async {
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
        let abs = last.quantity.doubleValue(for: .degreeCelsius())
        let base = median(values)
        wristAbs = abs
        wristDev = values.count >= 2 ? abs - base : 0

        guard lastWristSampleDate != last.startDate else { return }
        lastWristSampleDate = last.startDate
        sendToPhone(["wabs": abs, "wdev": wristDev ?? 0, "t": Date().timeIntervalSince1970])
    }

    private func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }

    // MARK: 报警

    private func evaluate(_ bpm: Double) {
        let over = bpm >= hrHigh || (bpm > 0 && bpm < hrLow)
        if over {
            if !alerting {
                alerting = true
                fireHaptic()
                startAlertLoop()
                sendToPhone(["hrAlert": 1, "hr": bpm])
            }
        } else {
            if alerting {
                alerting = false
                alertTimer?.invalidate()
                alertTimer = nil
            }
            statusText = bpm >= hrWarn ? "心率偏快" : "守夜中"
        }
    }

    private func startAlertLoop() {
        alertTimer?.invalidate()
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.fireHaptic() }
        }
        RunLoop.main.add(t, forMode: .common)
        alertTimer = t
    }

    private func fireHaptic() {
        WKInterfaceDevice.current().play(.notification)
        beep()
        if alerting { statusText = "心率越线" }
    }

    // MARK: 手腕上的声音（震动之外再补一声，吵不醒也听得见）

    private func beep() {
        let audio = AVAudioSession.sharedInstance()
        // 手表上麦克风和扬声器抢同一套音频硬件：录音占着的时候切播放会失败，一声都出不来。
        // 所以顺序是「先让出麦克风 → 切播放 → 响 → 再把麦克风接回来」。
        recorder?.pause()
        try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
        do {
            try audio.setCategory(.playback, mode: .default, options: [.duckOthers])
            try audio.setActive(true)
        } catch {
            micNote = "扬声器没切过去：\(error.localizedDescription)"
        }
        if beeper == nil, let d = Self.tone(freq: 880, seconds: 0.28) {
            beeper = try? AVAudioPlayer(data: d)
            beeper?.volume = 0.9
            beeper?.prepareToPlay()
        }
        beeper?.currentTime = 0
        beeper?.play()

        // 响完把麦克风接回来，咳嗽计数继续
        beepRestoreTask?.cancel()
        beepRestoreTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.restoreListening()
        }
    }

    /// 响完恢复录音通道
    private func restoreListening() {
        guard micListening, let r = recorder else { return }
        let audio = AVAudioSession.sharedInstance()
        try? audio.setActive(false, options: [.notifyOthersOnDeactivation])
        do {
            try audio.setCategory(.record, mode: .measurement, options: [])
            try audio.setActive(true)
            if !r.isRecording { _ = r.record() }
            micNote = "在听"
        } catch {
            micNote = "麦克风没接回来：\(error.localizedDescription)"
        }
    }

    /// 现场合成一小段正弦 WAV，不额外塞素材文件
    static func tone(freq: Double, seconds: Double, gain: Double = 0.55) -> Data? {
        let rate = 44100.0
        let count = Int(rate * seconds)
        var samples = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / rate
            // 首尾淡入淡出，避免爆音
            let fade = min(1.0, min(t / 0.02, (seconds - t) / 0.05))
            let v = sin(2 * .pi * freq * t) * gain * max(0, fade)
            let iv = Int16(max(-1, min(1, v)) * 32767)
            withUnsafeBytes(of: iv.littleEndian) { samples.append(contentsOf: $0) }
        }
        var wav = Data()
        func put(_ s: String) { wav.append(contentsOf: Array(s.utf8)) }
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        put("RIFF"); put32(UInt32(36 + samples.count)); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1); put32(UInt32(rate))
        put32(UInt32(rate) * 2); put16(2); put16(16)
        put("data"); put32(UInt32(samples.count))
        wav.append(samples)
        return wav
    }

    /// 手动试一次警示（震动 + 两声），用来确认腕上听得见
    func testAlert() {
        fireHaptic()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            self.beep()
        }
        statusText = "试警示"
    }

    /// 手机判定越线时传来的警报
    private func phoneAlert(_ on: Bool) {
        alertFromPhone = on
        if on {
            fireHaptic()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                WKInterfaceDevice.current().play(.notification)
            }
        }
    }
}

// MARK: - WCSession

extension WorkoutManager: WCSessionDelegate {

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let reachable = session.isReachable
        let state = activationState == .activated ? "通道已激活" : (error != nil ? "激活失败" : "激活中")
        Task { @MainActor in
            self.phoneReachable = reachable
            self.channelState = state
            if activationState == .activated { self.flushPending() }
            if let error { self.statusText = "通道：\(error.localizedDescription)" }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.phoneReachable = reachable }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.handle(message) }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            self.handle(message)
            replyHandler(["ok": 1])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in self.handle(userInfo) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.handle(applicationContext) }
    }

    private func handle(_ msg: [String: Any]) {
        if let on = msg["alert"] as? Int { phoneAlert(on == 1) }
        if let cmd = msg["cmd"] as? String {
            switch cmd {
            case "start":
                if !running { Task { _ = await requestAuthorization(); start() } }
            case "stop":
                stop()
            case "ping":
                sendToPhone(["pong": 1, "running": running ? 1 : 0])
            default: break
            }
        }
    }
}

// MARK: - HKWorkoutSessionDelegate

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession,
                                    didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) { }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let desc = error.localizedDescription
        Task { @MainActor in
            self.statusText = "会话出错：\(desc)"
            self.running = false
        }
    }
}

// MARK: - HKLiveWorkoutBuilderDelegate

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) { }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder,
                                    didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(hrType),
              let stats = workoutBuilder.statistics(for: hrType),
              let quantity = stats.mostRecentQuantity() ?? stats.averageQuantity() else { return }
        let bpm = quantity.doubleValue(for: HKUnit(from: "count/min"))
        Task { @MainActor in
            guard bpm > 0 else { return }
            self.heartRate = bpm
            self.peakHR = max(self.peakHR, bpm)
            self.beatCount += 1
            self.evaluate(bpm)

            // 每 5 秒往 iPhone 发一包，别把通道刷爆
            let now = Date()
            if let last = self.lastHRSentAt, now.timeIntervalSince(last) < 5 { return }
            self.lastHRSentAt = now
            self.sendToPhone(["hr": bpm, "t": now.timeIntervalSince1970])
        }
    }
}
