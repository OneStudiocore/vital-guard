import Foundation

/// 判定结论
enum FusionVerdict {
    case realFever        // 真发烧：手腕热、环境不热，心率也跟上
    case wristSaysFever   // 表面凉 / 环境凉，但手腕皮温升、读数高 → 信手腕，真烧
    case beddingHeat      // 表面热 + 手腕也热 → 捂在被窝里，读数虚高
    case ambientHeat      // 环境热但手腕不热 → 房间热，读数可疑
    case normal
    case noReading

    var title: String {
        switch self {
        case .realFever: return "真发烧"
        case .wristSaysFever: return "真发烧（手腕证实）"
        case .beddingHeat: return "疑似被窝捂热"
        case .ambientHeat: return "环境热，读数虚高"
        case .normal: return "正常"
        case .noReading: return "等体温计读数"
        }
    }

    var advice: String {
        switch self {
        case .realFever: return "读数可信，按体温处理，多喝温水"
        case .wristSaysFever: return "表面不热但手腕在升，是真的在烧"
        case .beddingHeat: return "把手伸出被窝，5 分钟后重测一次"
        case .ambientHeat: return "房间或被子太热，先降环境温度再测"
        case .normal: return "没有异常"
        case .noReading: return "腋下体温计读数敲进来才算得准"
        }
    }

    /// 0 正常 / 1 注意 / 2 报警
    var level: Int {
        switch self {
        case .realFever, .wristSaysFever: return 2
        case .beddingHeat, .ambientHeat: return 1
        case .normal, .noReading: return 0
        }
    }
}

/// 一次判定的输入
struct FusionInput {
    var reading: Double?      // 腋下体温计原始读数
    var wristDev: Double?     // 手腕皮温 相对今晚基线 的偏差（Apple 只给偏差）
    var ambientDev: Double?   // 第二路（屏幕下/环境）相对基线偏差，缺就退化成单路
    var hrNow: Double
    var hrBase: Double
}

struct FusionResult {
    var verdict: FusionVerdict
    var corrected: Double?    // 修正后的体温
    var confidence: Int       // 把握 %
    var detail: String
}

enum Fusion {

    /// 发烧时每升 1℃ 静息心率大约快 10 次/分
    static let bpmPerDegree: Double = 10

    static func judge(_ i: FusionInput) -> FusionResult {
        guard let reading = i.reading else {
            return FusionResult(verdict: .noReading, corrected: nil,
                                confidence: 0, detail: "还没有体温计读数")
        }

        let hrRise = i.hrBase > 0 ? i.hrNow - i.hrBase : 0
        let hrSupports = hrRise >= 6          // 心率明显跟上
        let hrFlat = hrRise < 4               // 心率几乎没动

        let high = reading >= 37.3

        // ── 有第二路（环境/表面温度）：走你描述的双传感器差分 ──
        if let amb = i.ambientDev {
            let wrist = i.wristDev ?? 0
            let wristHot = wrist >= 0.3
            let wristCold = wrist <= 0.1
            let ambHot = amb >= 0.5
            let ambCold = amb <= 0.2

            if ambCold && wristHot {
                // 表面凉、手腕热：手腕那一路是真的
                return FusionResult(verdict: high ? .wristSaysFever : .normal,
                                    corrected: reading,
                                    confidence: 85,
                                    detail: String(format: "表面 %+.1f℃ 不热，手腕 %+.1f℃ 在升", amb, wrist))
            }
            if ambHot && wristHot {
                // 两路一起热：被窝里的热空气把读数顶起来了
                let fixed = clampCorrection(reading - 0.6, from: reading)
                return FusionResult(verdict: high ? .beddingHeat : .normal,
                                    corrected: fixed,
                                    confidence: 82,
                                    detail: String(format: "表面 %+.1f℃ 和手腕 %+.1f℃ 一起高，像被窝捂的", amb, wrist))
            }
            if ambHot && wristCold {
                let fixed = clampCorrection(reading - 0.5, from: reading)
                return FusionResult(verdict: high ? .ambientHeat : .normal,
                                    corrected: fixed,
                                    confidence: 75,
                                    detail: String(format: "表面 %+.1f℃ 高、手腕 %+.1f℃ 没动，环境热", amb, wrist))
            }
            if !ambHot && wristCold && !high {
                return FusionResult(verdict: .normal, corrected: reading,
                                    confidence: 85, detail: "两路都平稳")
            }
            // 两路都凉但读数高 → 只用读数，谨慎报
        }

        // ── 只有单路（手腕皮温）+ 心率 ──
        if high {
            if hrSupports && !hrFlat {
                return FusionResult(verdict: .realFever, corrected: reading,
                                    confidence: i.wristDev != nil ? 80 : 72,
                                    detail: String(format: "心率 %+.0f 跟上了，读数站得住", hrRise))
            }
            if hrFlat {
                let fixed = clampCorrection(reading - 0.7, from: reading)
                let w = i.wristDev.map { String(format: "，手腕 %+.1f℃", $0) } ?? ""
                return FusionResult(verdict: .beddingHeat, corrected: fixed,
                                    confidence: (i.wristDev ?? 0) >= 0.3 ? 78 : 62,
                                    detail: "心率没跟上" + w + "，可能是捂热")
            }
            return FusionResult(verdict: .realFever, corrected: reading,
                                confidence: 55, detail: "心率变化不明显，先按读数看")
        }

        return FusionResult(verdict: .normal, corrected: reading,
                            confidence: 80,
                            detail: hrFlat ? "读数正常、心率平稳" : "读数正常")
    }

    /// 单次修正幅度硬限 ±0.8℃，别把 38.6 直接压成 37
    static func clampCorrection(_ corrected: Double, from reading: Double) -> Double {
        let v = min(max(corrected, reading - 0.8), reading + 0.8)
        return (v * 100).rounded() / 100
    }

        /// 最近 N 个读数的中位数，用来做「今晚基线」
    static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }
}

/// Mac 端（本机 Ollama）返回的分析结果
struct AIAnalysis: Codable {
    var verdict: String
    var level: Int
    var why: String
    var advice: String
    var model: String?
    var seconds: Double?
    var failed: Bool?
}

/// 手机自己那次分析：纯规则，不依赖任何模型，永远有结果
enum LocalReader {
    static func read(temp: Double?, hr: Double?, spo2: Double?,
                     ecg: String?, fusion: FusionResult?) -> (level: Int, text: String) {
        var level = 0
        var items: [String] = []

        if let t = temp {
            if t >= 39.0 { level = max(level, 2); items.append(String(format: "体温 %.1f℃ 高热", t)) }
            else if t >= 38.5 { level = max(level, 2); items.append(String(format: "体温 %.1f℃ 高烧", t)) }
            else if t >= 37.3 { level = max(level, 1); items.append(String(format: "体温 %.1f℃ 发烧", t)) }
            else { items.append(String(format: "体温 %.1f℃ 正常", t)) }
        }
        if let h = hr, h > 0 {
            if h >= 130 { level = max(level, 2); items.append("心率 \(Int(h)) 过快") }
            else if h >= 115 { level = max(level, 1); items.append("心率 \(Int(h)) 偏快") }
            else if h < 50 { level = max(level, 1); items.append("心率 \(Int(h)) 偏慢") }
            else { items.append("心率 \(Int(h)) 正常") }
        }
        if let s = spo2 {
            if s < 92 { level = max(level, 2); items.append("血氧 \(Int(s))% 过低") }
            else if s < 94 { level = max(level, 1); items.append("血氧 \(Int(s))% 偏低") }
            else { items.append("血氧 \(Int(s))% 正常") }
        }
        if let e = ecg, !e.isEmpty {
            if e.contains("房颤") { level = max(level, 2); items.append("心电图提示房颤") }
            else if e.contains("窦性") { items.append("心电图窦性心律") }
            else { level = max(level, 1); items.append("心电图未确认正常") }
        }
        if let f = fusion, f.verdict.level == 1 {
            items.append(f.verdict.title)
        }
        if items.isEmpty { return (0, "还没有数据") }
        let head = level >= 2 ? "需要处理" : (level == 1 ? "需要留意" : "正常")
        return (level, head + "：" + items.joined(separator: "，"))
    }
}
