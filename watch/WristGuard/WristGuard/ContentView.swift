import SwiftUI

struct ContentView: View {
    @StateObject private var m = WorkoutManager()
    @State private var ready = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                header
                hrBlock
                sendBlock
                wristBlock
                ecgBlock
                alertBlock
                controls
            }
            .padding(.horizontal, 4)
        }
        .background(Color.black.ignoresSafeArea())
        .task {
            ready = await m.requestAuthorization()
            m.startECGPolling()
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(macFresh ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(macFresh ? "Mac 在线" : "Mac 未连")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.55))
            Spacer()
            Text(m.channelState)
                .font(.system(size: 8))
                .foregroundStyle(m.channelState == "通道已激活" ? Color.green.opacity(0.8) : Color.orange.opacity(0.9))
            Spacer()
            Text(m.statusText)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(m.alerting || m.alertFromPhone ? .red : .white.opacity(0.55))
        }
    }

    private var hrBlock: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(m.heartRate > 0 ? String(format: "%.0f", m.heartRate) : "--")
                    .font(.system(size: 42, weight: .semibold, design: .rounded))
                    .foregroundStyle(.pink)
                Text("bpm")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.4))
            }
            Text("峰值 \(m.peakHR > 0 ? String(format: "%.0f", m.peakHR) : "--") · 采样 \(m.beatCount) 次")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(glass, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var sendBlock: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("已发 \(m.sentCount) 包 · Mac \(m.macOkCount)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text(sentAgo)
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.35))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12))
                    .foregroundStyle(.green.opacity(0.8))
                if m.droppedCount > 0 {
                    Text("缓冲 \(m.droppedCount)")
                        .font(.system(size: 7))
                        .foregroundStyle(.orange.opacity(0.9))
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var wristBlock: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("手腕皮温")
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.4))
                Text(wristText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text("血氧 \(m.spo2 > 0 ? String(format: "%.0f", m.spo2) : "--")%")
                .font(.system(size: 9))
                .foregroundStyle(.cyan.opacity(0.8))
            Text("咳 \(m.coughCount) · 鼻 \(m.noseCount)")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var ecgBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 9))
                    .foregroundStyle(.purple)
                Text("心电图")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Text(ecgTitle)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(m.ecgCls.contains("窦性") ? .green : .orange)
            }
            if m.ecgWave.count > 1 {
                WatchECGWave(mv: m.ecgWave)
                    .frame(height: 34)
            }
            Text(ecgSubtitle)
                .font(.system(size: 7))
                .foregroundStyle(.white.opacity(0.35))
                .lineLimit(2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(glass, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var ecgTitle: String {
        if m.ecgCls.isEmpty { return m.ecgNote }
        let hr = m.ecgHR > 0 ? String(format: " · %.0f", m.ecgHR) : ""
        return m.ecgCls + hr
    }

    private var ecgSubtitle: String {
        guard let at = m.ecgAt else { return "手表不开放心电图读取，这里显示手机读出来那份" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "测于 \(f.string(from: at)) · 来自手机"
    }

    private var alertBlock: some View {
        Group {
            if m.alertFromPhone {
                HStack(spacing: 3) {
                    Image(systemName: "bell.badge.fill")
                    Text("手机判定异常，已在震")
                }
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(Color.red.opacity(0.15), in: Capsule())
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            Button {
                if m.running { m.stop() } else { m.start() }
            } label: {
                Text(m.running ? "停止守夜" : "开始守夜")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(m.running ? .red : .green)

            Button {
                m.testAlert()
            } label: {
                Text("试警示")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.orange)

            Button {
                if m.micListening { m.stopListening() } else { m.startListening() }
            } label: {
                Text(m.micListening ? "麦克风：开" : "麦克风：关")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(m.micListening ? .teal : .gray)

            if !m.micNote.isEmpty {
                Text(m.micNote)
                    .font(.system(size: 7))
                    .foregroundStyle(.white.opacity(0.4))
                    .multilineTextAlignment(.center)
            }

            Text("手机也能远程开关；睡着手腕要贴紧")
                .font(.system(size: 7))
                .foregroundStyle(.white.opacity(0.28))
                .multilineTextAlignment(.center)
        }
    }

    private var macFresh: Bool {
        guard let d = m.macAt else { return false }
        return Date().timeIntervalSince(d) < 90
    }

    private var sentAgo: String {
        guard let d = m.lastSentAt else { return "还没发过" }
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s) 秒前" : "\(s / 60) 分钟前"
    }

    private var wristText: String {
        guard let a = m.wristAbs else { return "睡眠中才有" }
        if let d = m.wristDev {
            return String(format: "%.1f℃ %+.1f", a, d)
        }
        return String(format: "%.1f℃", a)
    }

    private var glass: some ShapeStyle {
        LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.03)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

#Preview {
    ContentView()
}

// 心电图小波形：手表屏幕小，只画曲线不画格
struct WatchECGWave: View {
    let mv: [Double]

    var body: some View {
        Canvas { ctx, size in
            guard mv.count > 1 else { return }
            let amp = max(mv.map { abs($0) }.max() ?? 0.5, 0.35)
            var path = Path()
            for (i, v) in mv.enumerated() {
                let px = size.width * CGFloat(i) / CGFloat(mv.count - 1)
                let py = size.height / 2 - size.height * 0.44 * CGFloat(v / amp)
                if i == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.stroke(path, with: .color(Color(red: 0.63, green: 0.55, blue: 0.98)),
                       style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
        }
    }
}
