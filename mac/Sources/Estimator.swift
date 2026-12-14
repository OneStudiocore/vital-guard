import Foundation
import SwiftUI

/// 体温纠偏：用「心率该升多少」去校验「体温读数是不是被捂高了」。
///
/// 原理很朴素：真发烧时，皮温升高和心率升高是一起来的（大致每升 1℃ 快 10 次/分）；
/// 而手插在被窝里、腋下刚被烘热，皮温会单独跳上去，心率跟不上。
/// 两者不同步，就说明这个读数里混了外部热源，按推算值往回拉。
enum EstimateKind {
    case insufficient
    case normal
    case likelyTrapped
    case hrSupported
    case hrHighTempLow
    case lowReading
}

struct TempEstimate {
    var observed: Double        // 体温计原始读数
    var corrected: Double       // 校正后
    var predicted: Double       // 心率推算的预期值
    var hrNow: Double
    var hrBase: Double
    var bias: Double            // 自己学到的「手感偏差」
    var residual: Double        // 去偏后 实测 - 预期
    var kind: EstimateKind
    var wristDev: Double?       // 手表手腕温度相对今晚基线的偏差

    var note: String {
        switch kind {
        case .insufficient: return "样本太少，先按实测显示"
        case .normal:       return "实测和心率推算对得上"
        case .likelyTrapped:return "心率没跟上，疑似被窝捂热"
        case .hrSupported:  return "心率同步升高，这读数基本是真的"
        case .hrHighTempLow:return "心率上去了体温没跟上，可能只是心跳快"
        case .lowReading:   return "比推算低，可能没夹够时间"
        }
    }

    var deltaText: String {
        let d = corrected - observed
        if abs(d) < 0.05 { return "未修正" }
        return String(format: "修正 %+.1f", d)
    }

    var confidencePercent: Int {
        switch kind {
        case .normal, .hrSupported: return 90
        case .hrHighTempLow: return 75
        case .likelyTrapped:
            // 手腕皮温也一起上去了 → 环境确实热，捂热判断更站得住
            return (wristDev ?? 0) >= 0.3 ? 78 : 60
        case .lowReading: return 55
        case .insufficient: return 30
        }
    }

    var color: Color {
        switch kind {
        case .likelyTrapped: return Color(red: 0.55, green: 0.72, blue: 1.0)
        case .lowReading: return Color(red: 0.98, green: 0.68, blue: 0.18)
        case .hrHighTempLow: return Color(red: 0.98, green: 0.68, blue: 0.18)
        default: return Color.white.opacity(0.55)
        }
    }
}

enum TempMath {
    /// 发烧时体温每升 1℃，静息心率大约快 10 次/分
    static let bpmPerDegree: Double = 10.0

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 0 { return (s[mid - 1] + s[mid]) / 2 }
        return s[mid]
    }
}
