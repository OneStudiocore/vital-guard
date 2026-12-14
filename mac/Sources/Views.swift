import SwiftUI
import Charts
import AppKit

// MARK: - 主界面

struct DashboardView: View {
    @ObservedObject var store: VitalsStore
    @State private var manualTemp: String = ""
    @State private var copied = false

    var body: some View {
        ZStack {
            background
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    alertBanner
                    HStack(spacing: 16) {
                        ForEach(VitalKind.metricCases) { kind in
                            MetricCard(
                                kind: kind,
                                sample: store.latest(kind),
                                level: store.level(for: kind),
                                age: store.ageText(for: kind),
                                hint: hintText(kind: kind),
                                series: store.series(kind, within: 1800),
                                estimate: kind == .temperature ? store.tempEstimate : nil,
                                effective: kind == .temperature ? store.effectiveTemp() : nil,
                                sourceText: kind == .temperature ? store.tempSourceText() : nil
                            )
                        }
                    }
                    soundCard
                    ecgCard
                    HStack(alignment: .top, spacing: 16) {
                        manualEntry
                        connectionCard
                    }
                    trendChart
                }
                .padding(22)
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 940, minHeight: 700)
        .sheet(isPresented: $store.showThresholds) {
            ThresholdSheet(store: store)
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [Color(red: 0.06, green: 0.07, blue: 0.10),
                     Color(red: 0.10, green: 0.08, blue: 0.12)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    // MARK: 声音（手表听出来的，只有次数）

    private var soundCard: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 2) {
                Text("今晚的声音")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Text(soundHint)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            }
            Spacer()
            soundNumber("咳嗽", store.coughCount, .init(red: 1.0, green: 0.62, blue: 0.35))
            soundNumber("擤鼻涕", store.noseCount, .init(red: 0.42, green: 0.85, blue: 0.80))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    // MARK: 心电图（手表测完，手机转发过来）

    private var ecgCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("心电图")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                if let e = store.ecg {
                    Text(e.cls)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(e.cls.contains("窦性") ? Color(red: 0.19, green: 0.78, blue: 0.48)
                                        : (e.cls.contains("无法") || e.cls.contains("未判读") ? .orange : .red))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.07), in: Capsule())
                }
                Spacer()
                if let e = store.ecg {
                    Text(ecgMeta(e))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            if let e = store.ecg, !e.mv.isEmpty {
                ECGWave(mv: e.mv)
                    .frame(height: 92)
            } else {
                Text("还没有心电图。手表上做一次「心电图」，一分钟内就会出现在这里。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(maxWidth: .infinity, minHeight: 92, alignment: .center)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func ecgMeta(_ e: ECGRecord) -> String {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        var parts = [f.string(from: e.at)]
        if let hr = e.hr, hr > 0 { parts.append(String(format: "平均 %.0f bpm", hr)) }
        parts.append("\(e.mv.count) 点")
        return parts.joined(separator: " · ")
    }

    private var soundHint: String {
        guard let at = store.lastSoundAt else { return "手表开着守夜就会开始数，只传次数不传录音" }
        let ago = Int(Date().timeIntervalSince(at))
        let when = ago < 60 ? "\(ago) 秒前" : "\(ago / 60) 分钟前"
        return "最近一次：\(store.lastSoundKind) · \(when)"
    }

    private func soundNumber(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text("\(value)")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(minWidth: 66, alignment: .trailing)
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(Color(red: 0.95, green: 0.27, blue: 0.27).opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(red: 0.98, green: 0.42, blue: 0.42))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("夜间守护")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                Text("每 30 秒一次 · \(store.lastReceive.map { "最近数据 " + timeAgo($0) } ?? "还没收到手机数据")")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            HStack(spacing: 7) {
                Circle()
                    .fill(store.serverRunning ? Color(red: 0.19, green: 0.78, blue: 0.48) : Color.orange)
                    .frame(width: 8, height: 8)
                Text(store.serverStatusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(.white.opacity(0.07)))
            .overlay(Capsule().stroke(.white.opacity(0.10), lineWidth: 1))

            Button {
                store.showThresholds = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 警报条

    @ViewBuilder
    private var alertBanner: some View {
        if let text = store.alertText {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .bold))
                VStack(alignment: .leading, spacing: 2) {
                    Text("指标已越过警报线：\(text)")
                        .font(.system(size: 14, weight: .semibold))
                    Text("先把妈妈叫醒，别一个人扛。这个提醒每 60 秒响一次。")
                        .font(.system(size: 11))
                        .opacity(0.8)
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(red: 0.72, green: 0.13, blue: 0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 1)
            )
        }
    }

    // MARK: 手动体温

    private var manualEntry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("手动记录体温", systemImage: "pencil.and.list.clipboard")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text("Apple Watch 测不了体核温度，腋下体温计读数请敲在这里。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                TextField("例如 38.2", text: $manualTemp)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.08)))
                    .frame(width: 150)
                    .onSubmit(commitTemp)
                Text("°C")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Button("记下") { commitTemp() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10)
                        .fill(Color(red: 0.95, green: 0.27, blue: 0.27)))
                Spacer()
            }

            HStack(spacing: 8) {
                ForEach([37.5, 38.0, 38.5, 39.0], id: \.self) { v in
                    Button(String(format: "%.1f", v)) {
                        store.ingest(kind: .temperature, value: v, source: "手动")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.white.opacity(0.07)))
                }
                Spacer()
            }

            if !store.calibNote.isEmpty {
                Text(store.calibNote)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(red: 0.45, green: 0.9, blue: 0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func commitTemp() {
        let cleaned = manualTemp.replacingOccurrences(of: "，", with: ".")
            .trimmingCharacters(in: .whitespaces)
        if let v = Double(cleaned), v > 30, v < 45 {
            store.ingest(kind: .temperature, value: v, source: "手动")
            manualTemp = ""
        } else {
            manualTemp = ""
        }
    }

    // MARK: 连接卡

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("手机往这台 Mac 推数据", systemImage: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))

            HStack(spacing: 8) {
                Text("http://\(store.localAddress):8787/vitals")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(red: 0.55, green: 0.82, blue: 1.0))
                    .textSelection(.enabled)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("http://\(store.localAddress):8787/vitals", forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                Spacer()
                Button("刷新地址") { store.refreshAddress() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.06)))

            Text(store.lastReceiptSummary)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Image(systemName: "info.circle").font(.system(size: 10))
                Text("手机与 Mac 必须在同一个 Wi-Fi。iOS 快捷指令里用「获取 URL 内容」POST 上面这个地址即可。")
                    .font(.system(size: 10.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white.opacity(0.4))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    // MARK: 趋势

    private var trendChart: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("最近 30 分钟", systemImage: "chart.xyaxis.line")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text("心率 0–160 · 体温 35–41 · 血氧 80–100")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
            let points = store.series(.heartRate, within: 1800)
            if points.count > 1 {
                Chart(points) { s in
                    LineMark(x: .value("时间", s.timestamp), y: .value("bpm", s.value))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(Color(red: 0.98, green: 0.42, blue: 0.42))
                    AreaMark(x: .value("时间", s.timestamp), y: .value("bpm", s.value))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(LinearGradient(
                            colors: [Color(red: 0.98, green: 0.42, blue: 0.42).opacity(0.28), .clear],
                            startPoint: .top, endPoint: .bottom))
                }
                .chartYScale(domain: 40...150)
                .frame(height: 150)
            } else {
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.2))
                        Text("攒够两个点就画曲线")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    Spacer()
                }
                .frame(height: 150)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.white.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 1)
            )
    }

    private func hintText(kind: VitalKind) -> String {
        guard let s = store.latest(kind) else {
            switch kind {
            case .temperature: return "敲一个体温计读数开始"
            case .heartRate: return "等手机推第一包心率"
            case .spo2: return "等手表血氧样本"
            case .wristTemp: return "睡着后手表才采"
            }
        }
        let value = kind == .temperature ? (store.effectiveTemp() ?? s.value) : s.value
        return store.thresholds.hint(for: kind, value: value)
    }

    private func timeAgo(_ date: Date) -> String {
        let d = max(0, Date().timeIntervalSince(date))
        if d < 60 { return "\(Int(d)) 秒前" }
        if d < 3600 { return "\(Int(d / 60)) 分钟前" }
        return "\(Int(d / 3600)) 小时前"
    }
}

// MARK: - 指标卡

struct MetricCard: View {
    let kind: VitalKind
    let sample: VitalSample?
    let level: Level
    let age: String
    let hint: String
    let series: [VitalSample]
    let estimate: TempEstimate?
    let effective: Double?
    let sourceText: String?

    private var displayValue: String {
        if kind == .temperature {
            if let v = effective { return String(format: "%.1f", v) }
            if let e = estimate { return String(format: "%.1f", e.corrected) }
            return "--"
        }
        return sample?.valueText ?? "--"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(level.color)
                Text(kind.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text(level.label)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(level.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(level.color.opacity(0.16)))
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(displayValue)
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundStyle(sample == nil ? .white.opacity(0.25) : .white)
                    .contentTransition(.numericText())
                Text(kind.unit)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
            }

            if kind == .temperature, let src = sourceText {
                Text(src)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            } else if let e = estimate {
                correctionLine(e)
            } else if let src = sourceText {
                Text(src)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            }

            Text(hint)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(2)
                .frame(height: 30, alignment: .top)

            sparkline
                .frame(height: 34)

            Text(age)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.35))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(level.color.opacity(level == .ok ? 0.12 : 0.38), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func correctionLine(_ e: TempEstimate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("实测 \(String(format: "%.1f", e.observed))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
                Text("·")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.25))
                Text(e.deltaText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(e.color)
                Spacer()
                Text("把握 \(e.confidencePercent)%")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.35))
            }
            Text(e.note)
                .font(.system(size: 10))
                .foregroundStyle(e.color.opacity(0.9))
            if e.hrBase > 0 {
                Text("心率基线 \(Int(e.hrBase)) → 现 \(Int(e.hrNow))")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.32))
            }
            if let w = e.wristDev {
                Text(String(format: "手腕皮温 %+.1f℃（相对今晚）", w))
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.32))
            }
        }
    }

    @ViewBuilder
    private var sparkline: some View {
        if series.count > 1 {
            Chart(series) { s in
                LineMark(x: .value("t", s.timestamp), y: .value("v", s.value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(level.color)
                    .lineStyle(StrokeStyle(lineWidth: 1.8))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartPlotStyle { $0.background(.clear) }
        } else {
            Rectangle()
                .fill(.clear)
                .overlay(
                    Rectangle()
                        .fill(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.02)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(height: 1)
                )
        }
    }
}

// MARK: - 阈值设置

struct ThresholdSheet: View {
    @ObservedObject var store: VitalsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("警报阈值")
                .font(.system(size: 18, weight: .bold))
            Text("默认值是按发烧场景设的，觉得吵就往上挪一点。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                GridRow {
                    Text("体温 偏高").font(.system(size: 12))
                    TextField("37.3", value: $store.thresholds.tempWarnHigh, format: .number.precision(.fractionLength(1)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("警报").font(.system(size: 12))
                    TextField("38.5", value: $store.thresholds.tempCritHigh, format: .number.precision(.fractionLength(1)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                }
                GridRow {
                    Text("心率 偏高").font(.system(size: 12))
                    TextField("105", value: $store.thresholds.hrWarnHigh, format: .number.precision(.fractionLength(0)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("警报").font(.system(size: 12))
                    TextField("130", value: $store.thresholds.hrCritHigh, format: .number.precision(.fractionLength(0)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                }
                GridRow {
                    Text("血氧 偏低").font(.system(size: 12))
                    TextField("94", value: $store.thresholds.spo2WarnLow, format: .number.precision(.fractionLength(0)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                    Text("警报").font(.system(size: 12))
                    TextField("90", value: $store.thresholds.spo2CritLow, format: .number.precision(.fractionLength(0)))
                        .textFieldStyle(.roundedBorder).frame(width: 70)
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已学到的读数偏差")
                        .font(.system(size: 11, weight: .medium))
                    Text(store.learnedBias == 0
                         ? "还没有，多记几次就准了"
                         : String(format: "平均偏高 %.1f℃，会从新读数里扣掉", store.learnedBias))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("归零") { store.resetBias() }
                    .font(.system(size: 11))
            }

            Divider()
            HStack {
                Button(role: .destructive) {
                    store.clearHistory()
                } label: { Text("清空 24 小时记录") }
                Spacer()
                Button("完成") { store.showThresholds = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}

// MARK: - 波形绘制

struct ECGWave: View {
    let mv: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard mv.count > 1 else { return }
            let amp = max(mv.map { abs($0) }.max() ?? 0.5, 0.35)

            // 淡格网，像心电图纸
            var grid = Path()
            let step: CGFloat = 12
            var x: CGFloat = 0
            while x < size.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)); x += step }
            var y: CGFloat = 0
            while y < size.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)); y += step }
            ctx.stroke(grid, with: .color(.white.opacity(0.05)), lineWidth: 0.5)

            var path = Path()
            for (i, v) in mv.enumerated() {
                let px = size.width * CGFloat(i) / CGFloat(mv.count - 1)
                let py = size.height / 2 - size.height * 0.44 * CGFloat(v / amp)
                if i == 0 { path.move(to: CGPoint(x: px, y: py)) }
                else { path.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.stroke(path, with: .color(Color(red: 0.42, green: 0.85, blue: 0.80)),
                       style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
    }
}
