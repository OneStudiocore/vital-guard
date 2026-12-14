import SwiftUI

struct ContentView: View {
    @StateObject private var m = HealthManager()
    @State private var tempInput = ""
    @FocusState private var focus: Bool

    var body: some View {
        TabView {
            overviewTab
                .tabItem { Label("守夜", systemImage: "heart.text.square") }
            soundTab
                .tabItem { Label("声音", systemImage: "waveform") }
            recordTab
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }
        }
        .preferredColorScheme(.dark)
        .onChange(of: m.liveHRAt) { _, _ in }
    }

    private var overviewTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusStrip
                    vitalsRow
                    fusionCard
                    wristCard
                    watchHealthCard
                    ecgCard
                    aiCard
                    alarmCard
                    inputCard
                    linkCard
                }
                .padding(16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("守夜中继")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(m.running ? "停止" : "开始") {
                        if m.running { m.stop() } else { m.start() }
                    }
                    .tint(m.running ? .red : .green)
                }
            }
            .task {
                await m.requestAuthorization()
                await m.pullLatestFromMac()
                // 打开 App 就自动开始守夜：后台音频保活一起来，锁屏后轮询和报警才不会被系统掐掉
                m.start()
            }
        }
    }

    // 声音：咳嗽 / 擤鼻涕次数
    private var soundTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    soundCard
                    Text("手表用麦克风听音量，只在表上判「这一下是短促咳声还是拖长的摩擦声」，只把次数和发生时间发出来。录音文件不保存、不上传，判完就丢。它分不清咳嗽和喷嚏，也分不清擤鼻涕和清嗓子，只能当个大概次数给妈妈看。")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("声音")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var recordTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) { logCard }
                    .padding(16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("记录")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var soundCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今晚的声音")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(soundFreshText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            HStack(spacing: 12) {
                soundBig("咳嗽", "\(m.coughCount)", "次", .orange)
                soundBig("擤鼻涕", "\(m.noseCount)", "次", .teal)
            }
            Text("最近一次：\(m.lastSoundKind ?? "还没有")")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func soundBig(_ title: String, _ value: String, _ unit: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var soundFreshText: String {
        guard let d = m.lastSoundAt else { return "还没收到" }
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) 秒前有动静" : "\(s / 60) 分钟前有动静"
    }

    // 顶部状态
    private var statusStrip: some View {
        Button {
            Task { await m.pullLatestFromMac() }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill((m.lanFresh || m.macOnline) ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(macStatusText)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text((m.lanFresh || m.macOnline) ? "走局域网" : "点一下重试")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.glass, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 手表不直连手机（跨 bundle 的 WatchConnectivity 本来就通不了），
    /// 所以这里只报「Mac 中继通不通」，通了就说明手表数据正在路上。
    private var macStatusText: String {
        if m.lanFresh, let at = m.lanLastAt {
            let age = max(0, Int(Date().timeIntervalSince(at).rounded()))
            return "局域网直收 · \(age) 秒前 · \(m.lanPackets) 包"
        }
        if m.macOnline {
            let age = Int(m.macDataAge.rounded())
            return "Mac 在线 · 手表数据 \(max(0, age)) 秒前"
        }
        return m.macError.isEmpty ? "正在连 Mac…" : m.macError
    }

    // 三个大指标
    private var vitalsRow: some View {
        HStack(spacing: 10) {
            metricCard("心率", value: hrText, unit: "bpm", tint: .pink,
                       sub: ageText(m.liveHRAt))
            metricCard("血氧", value: spo2Text, unit: "%", tint: .cyan,
                       sub: ageText(sampleDate("spo2")))
            metricCard("体温", value: correctedText, unit: "°C", tint: .orange,
                       sub: rawText)
        }
    }

    private func metricCard(_ title: String, value: String, unit: String,
                            tint: Color, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Text(sub)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // 判定
    private var fusionCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(m.fusion?.verdict.title ?? "还没判定")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(verdictColor)
                Spacer()
                if let f = m.fusion {
                    Text("把握 \(f.confidence)%")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            if let f = m.fusion {
                Text(f.detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                Text(f.verdict.advice)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                Text("先敲一个体温计读数，再戴上手表")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(verdictColor.opacity(0.35), lineWidth: 1)
        )
    }

    // 手腕皮温
    private var wristCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("手腕皮温")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(wristDevText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
            Text("苹果只在睡着时采，一晚一个值，所以只能看相对今晚基线的偏差；绝对值不代表体核温度。")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("环境温度")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                Text(ambientDevText)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                Text("在下面的「体温」卡里一起调")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }


    // 直接从手表取数（健康库通道）
    private var watchHealthCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("从手表取数 · 健康库")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(pullText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            HStack(spacing: 14) {
                watchHealthItem("心率", hrText, "bpm", .pink)
                watchHealthItem("血氧", spo2Text, "%", .cyan)
                watchHealthItem("腕温", wristAbsText, "°C", .orange)
                watchHealthItem("心电图", m.ecgClass ?? "--", "", .purple)
            }
            Text("Apple 不开放蓝牙直读手表传感器，这条路走的是手表自己写进健康的记录：心率几分钟一条、血氧和心电图要你手动测过才有，晚几十秒到几分钟，但不需要手表开着我们的 App。")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await m.pullWatchHealth() }
            } label: {
                Label("立即取数", systemImage: "arrow.down.circle")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // 最近一次心电图：判读 + 平均心率 + 波形
    private var ecgCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("最近一次心电图")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                if let c = m.ecgClass {
                    Text(c)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(c.contains("窦性") ? .green : (c.contains("无法") ? .orange : .red))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.08), in: Capsule())
                }
                Spacer()
                Text(ecgMetaText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }

            if m.ecgWave.count > 1 {
                ECGWaveView(mv: m.ecgWave)
                    .frame(height: 70)
            } else {
                Text(m.ecgClass == nil
                     ? "还没测过。戴上手表打开「心电图」App 测一次，30 秒后自动进这里，并同步给 Mac。"
                     : "这次只拿到判读，没读到波形（可能健康权限里没给「心电图」的完整读取）。")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.35))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .center)
            }

            Text("波形只在本机和 Mac 上画，不上传云端；判读结果是 Apple 手表自己给的，不是诊断。")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.3))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var ecgMetaText: String {
        guard let at = m.ecgAt else { return "还没有" }
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        var parts = [f.string(from: at)]
        if let b = m.ecgBPM, b > 0 { parts.append(String(format: "平均 %.0f bpm", b)) }
        if !m.ecgWave.isEmpty { parts.append("\(m.ecgWave.count) 点") }
        return parts.joined(separator: " · ")
    }

    private func watchHealthItem(_ title: String, _ value: String, _ unit: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
    }

    private var pullText: String {
        guard let d = m.lastHealthPull else { return "还没取到" }
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) 秒前取到" : "\(s / 60) 分钟前取到"
    }

    private var wristAbsText: String {
        guard let v = m.wristAbsTemp else { return "--" }
        return String(format: "%.1f", v)
    }

    // 双端分析
    private var aiCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("双端分析")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                if m.analyzing {
                    ProgressView().controlSize(.mini)
                }
                Button("分析一次") {
                    Task { await m.analyzeNow() }
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            // 手机自己那次
            VStack(alignment: .leading, spacing: 3) {
                Text("iPhone · 规则引擎")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.cyan.opacity(0.85))
                Text(m.localAI.isEmpty ? "还没分析" : m.localAI)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Mac 那次
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Mac · 本机模型")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.green.opacity(0.85))
                    if let a = m.macAI, let model = a.model {
                        Text(model)
                            .font(.system(size: 8))
                            .foregroundStyle(.white.opacity(0.3))
                    }
                    Spacer()
                    if let a = m.macAI, let s = a.seconds {
                        Text("\(String(format: "%.1f", s))s")
                            .font(.system(size: 8))
                            .foregroundStyle(.white.opacity(0.3))
                    }
                }
                if let a = m.macAI {
                    Text(a.verdict)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(a.level >= 2 ? .red : (a.level == 1 ? .orange : .green))
                    if !a.why.isEmpty {
                        Text(a.why)
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !a.advice.isEmpty {
                        Text("→ " + a.advice)
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("还没等到 Mac 回话")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.35))
                }
            }

            // 心电图摘要
            Text(ecgLine)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.4))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var ecgLine: String {
        guard let c = m.ecgClass else { return "心电图：还没有样本（手表做一次就会自动进来）" }
        let bpm = m.ecgBPM.map { String(format: " · 平均 %.0f bpm", $0) } ?? ""
        return "心电图最新：\(c)\(bpm)"
    }

    // 报警
    private var alarmCard: some View {
        HStack(spacing: 12) {
            Image(systemName: m.alerting ? "bell.badge.fill" : "bell.slash")
                .font(.system(size: 22))
                .foregroundStyle(m.alerting ? Color.red : Color.white.opacity(0.3))
            VStack(alignment: .leading, spacing: 2) {
                Text(m.alerting ? "正在报警" : "安静守夜")
                    .font(.caption.weight(.semibold))
                Text("越线会响木琴音 + 连续震动，手表也会震")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.4))
            }
            Spacer()
            VStack(spacing: 6) {
                Button(m.alarmMuted ? "解除静音" : "静音") { m.toggleMute() }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(m.alarmMuted ? .orange : .gray)
                Button("试警示") { m.testAlert() }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // 体温：唯一的入口，体核温度 + 室温都在这里
    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("体温")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                if let t = m.readings.first(where: { $0.key == "temp" })?.value {
                    Text(String(format: "%.1f", t))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.orange)
                        .contentTransition(.numericText())
                    Text("°C")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }

            HStack(spacing: 8) {
                TextField("38.2", text: $tempInput)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus)
                    .frame(maxWidth: .infinity)
                Button("记下") {
                    if let v = Double(tempInput) { m.setReading(v) }
                    focus = false
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.regular)
            }

            HStack(spacing: 6) {
                ForEach([37.5, 38.0, 38.5, 39.0], id: \.self) { v in
                    Button(String(format: "%.1f", v)) {
                        tempInput = String(format: "%.1f", v)
                        m.setReading(v)
                        focus = false
                    }
                    .font(.caption2.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Spacer()
                Button {
                    stepTemp(-0.1)
                } label: { Image(systemName: "minus") }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button {
                    stepTemp(0.1)
                } label: { Image(systemName: "plus") }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }

            Divider().overlay(.white.opacity(0.12))

            HStack(spacing: 8) {
                Text("室温")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                Button { stepAmbient(-0.5) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                Text(String(format: "%.1f℃", m.ambientTemp ?? 24))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(minWidth: 52)
                Button { stepAmbient(0.5) } label: { Image(systemName: "plus.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                Text("只用来看是真发烧还是屋里热")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.3))
                Spacer()
            }

            HStack(spacing: 8) {
                Button("让手表开始测") { m.remoteStartWatch() }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("让手表停") { m.remoteStopWatch() }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func stepTemp(_ d: Double) {
        let base = Double(tempInput) ?? m.readings.first(where: { $0.key == "temp" })?.value ?? 37.0
        let v = ((base + d) * 10).rounded() / 10
        tempInput = String(format: "%.1f", v)
        m.setReading(v)
    }

    private func stepAmbient(_ d: Double) {
        let v = ((m.ambientTemp ?? 24) + d)
        m.setAmbient(max(10, min(40, v)))
    }

    // Mac 链路
    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("送到 Mac")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            TextField("http://192.168.1.108:8787/vitals", text: Binding(
                get: { m.serverURL },
                set: { m.serverURL = $0 }))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Text(m.lastPush.map { "上次成功：\($0.formatted(date: .omitted, time: .standard))" } ?? "还没送过")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("日志")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
            ForEach(m.log.prefix(10), id: \.self) { line in
                Text(line)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: 文案

    private func sampleDate(_ key: String) -> Date? {
        m.readings.first(where: { $0.key == key })?.at
    }

    private var hrText: String {
        m.liveHR > 0 ? String(format: "%.0f", m.liveHR) : "--"
    }

    private var spo2Text: String {
        if let r = m.readings.first(where: { $0.key == "spo2" }) { return String(format: "%.0f", r.value) }
        return "--"
    }

    /// 体温卡只显示真实读数（手量 / Mac 校准后的值），
    /// 融合模型只用来给建议，不再偷偷改数字。
    private var correctedText: String {
        if let r = m.readings.first(where: { $0.key == "temp" }) { return String(format: "%.1f", r.value) }
        return "--"
    }

    private var rawText: String {
        guard let r = m.readings.first(where: { $0.key == "temp" }) else { return "等读数" }
        if let f = m.fusion, f.verdict != .normal {
            return String(format: "实测 %.1f · %@", r.value, f.verdict.title)
        }
        return String(format: "实测 %.1f", r.value)
    }

    private var wristDevText: String {
        guard let d = m.wristDev else { return "无数据" }
        let absText = m.wristAbsTemp.map { String(format: "%.1f℃", $0) } ?? "--"
        return String(format: "%@ · %+.1f℃", absText, d)
    }

    private var ambientDevText: String {
        guard let a = m.ambientTemp else { return "未输入" }
        return String(format: "%+.1f℃ vs 24℃", a - 24)
    }

    private func ageText(_ d: Date?) -> String {
        guard let d else { return "等第一包" }
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "\(max(s, 0)) 秒前" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        return "\(s / 3600) 小时前"
    }

    private var verdictColor: Color {
        switch m.fusion?.verdict.level ?? 0 {
        case 2: return .red
        case 1: return .orange
        default: return .green
        }
    }
}

enum Theme {
    static let bg = LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.09),
                                            Color(red: 0.02, green: 0.02, blue: 0.04)],
                                   startPoint: .top, endPoint: .bottom)
    static let glass = LinearGradient(colors: [Color.white.opacity(0.09), Color.white.opacity(0.03)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
}

#Preview {
    ContentView()
}

// 和 Mac 端同一套画法，保证两端看到的是同一条曲线
struct ECGWaveView: View {
    let mv: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard mv.count > 1 else { return }
            let amp = max(mv.map { abs($0) }.max() ?? 0.5, 0.35)
            var grid = Path()
            let step: CGFloat = 10
            var x: CGFloat = 0
            while x < size.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y: CGFloat = 0
            while y < size.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            ctx.stroke(grid, with: .color(.white.opacity(0.05)), lineWidth: 0.5)

            var path = Path()
            for (i, v) in mv.enumerated() {
                let px = size.width * CGFloat(i) / CGFloat(mv.count - 1)
                let py = size.height / 2 - size.height * 0.44 * CGFloat(v / amp)
                if i == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.stroke(path, with: .color(Color(red: 0.42, green: 0.85, blue: 0.80)),
                       style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
        }
    }
}
