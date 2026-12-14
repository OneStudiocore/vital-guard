import Foundation
import SwiftUI

// MARK: - 指标类型

enum VitalKind: String, Codable, CaseIterable, Identifiable {
    case temperature
    case heartRate
    case spo2
    case wristTemp

    var id: String { rawValue }

    /// 卡片上展示的三项
    static var metricCases: [VitalKind] { [.temperature, .heartRate, .spo2] }

    var title: String {
        switch self {
        case .temperature: return "体温"
        case .heartRate: return "心率"
        case .spo2: return "血氧"
        case .wristTemp: return "手腕温度"
        }
    }

    var unit: String {
        switch self {
        case .temperature: return "°C"
        case .heartRate: return "bpm"
        case .spo2: return "%"
        case .wristTemp: return "°C"
        }
    }

    var symbol: String {
        switch self {
        case .temperature: return "thermometer.medium"
        case .heartRate: return "heart.fill"
        case .spo2: return "drop.fill"
        case .wristTemp: return "waveform.path"
        }
    }

    /// 解析时接受的多种写法
    var aliases: [String] {
        switch self {
        case .temperature: return ["temp", "temperature", "bodytemp", "body_temp"]
        case .heartRate: return ["hr", "heart", "heartrate", "heart_rate", "bpm", "pulse"]
        case .spo2: return ["spo2", "sp02", "o2", "oxygen", "oxygensaturation", "bloodoxygen", "saO2".lowercased()]
        case .wristTemp: return ["wtemp", "wristtemp", "wrist_temp", "wrist", "wabs"]
        }
    }

    /// 合理的生理范围，超出直接丢掉，别把时间戳当体温
    var plausibleRange: ClosedRange<Double> {
        switch self {
        case .temperature: return 30...45
        case .heartRate: return 25...250
        case .spo2: return 50...100
        case .wristTemp: return 20...45
        }
    }

    var decimals: Int { self == .heartRate || self == .spo2 ? 0 : 1 }

    /// 超过这个秒数没有新数据，就认为该指标「超时」
    var staleAfter: TimeInterval {
        switch self {
        case .temperature: return 45 * 60   // 体温靠手量，40 分钟不刷新很正常
        case .heartRate: return 6 * 60      // 手表静息时采样本来就稀疏，别一停就喊超时
        case .spo2: return 30 * 60          // 手表血氧是零星测量的
        case .wristTemp: return 6 * 3600    // 只在睡眠中采，一晚一条
        }
    }
}

// MARK: - 状态等级

enum Level {
    case ok
    case warn
    case crit
    case stale

    var label: String {
        switch self {
        case .ok: return "正常"
        case .warn: return "偏高"
        case .crit: return "警报"
        case .stale: return "超时"
        }
    }

    var color: Color {
        switch self {
        case .ok: return Color(red: 0.19, green: 0.78, blue: 0.48)
        case .warn: return Color(red: 0.98, green: 0.68, blue: 0.18)
        case .crit: return Color(red: 0.95, green: 0.27, blue: 0.27)
        case .stale: return Color(white: 0.45)
        }
    }

    var rank: Int {
        switch self {
        case .ok: return 0
        case .stale: return 1
        case .warn: return 2
        case .crit: return 3
        }
    }
}

// MARK: - 阈值

struct Thresholds: Equatable {
    var tempWarnHigh: Double = 37.3
    var tempCritHigh: Double = 38.5
    var tempCritLow: Double = 35.5
    var hrWarnHigh: Double = 105
    var hrCritHigh: Double = 130
    var hrCritLow: Double = 45
    var spo2WarnLow: Double = 94
    var spo2CritLow: Double = 90

    func level(for kind: VitalKind, value: Double) -> Level {
        switch kind {
        case .temperature:
            if value >= tempCritHigh || value < tempCritLow { return .crit }
            if value >= tempWarnHigh { return .warn }
            return .ok
        case .heartRate:
            if value >= hrCritHigh || value < hrCritLow { return .crit }
            if value >= hrWarnHigh { return .warn }
            return .ok
        case .spo2:
            if value < spo2CritLow { return .crit }
            if value < spo2WarnLow { return .warn }
            return .ok
        case .wristTemp:
            return .ok
        }
    }

    func hint(for kind: VitalKind, value: Double) -> String {
        switch kind {
        case .temperature:
            if value >= 39.5 { return "高热，马上叫妈妈、考虑就医" }
            if value >= tempCritHigh { return "高热，物理降温 + 联系家长" }
            if value >= 38.1 { return "中度发热，补温水、隔 30 分钟复测" }
            if value >= 37.3 { return "低热，多喝温水、继续观察" }
            if value < tempCritLow { return "体温偏低，注意保暖" }
            return "体温在正常范围"
        case .heartRate:
            if value >= hrCritHigh { return "心率过快，停止活动、就医" }
            if value >= hrWarnHigh { return "心率偏快（发烧时代谢加快常见）" }
            if value < hrCritLow { return "心率偏慢，注意观察" }
            return "心率在正常范围"
        case .spo2:
            if value < spo2CritLow { return "血氧过低，立即就医" }
            if value < spo2WarnLow { return "血氧偏低，坐起来深呼吸后复测" }
            return "血氧在正常范围"
        case .wristTemp:
            return "只在睡着时才采，看偏差不看绝对值"
        }
    }
}

// MARK: - 采样点

struct VitalSample: Identifiable, Codable {
    var id: UUID = UUID()
    var kind: VitalKind
    var value: Double
    var timestamp: Date
    var source: String

    var valueText: String {
        String(format: "%.\(kind.decimals)f", value)
    }
}

// MARK: - 心电图（手表测完一次，手机从健康库读出来，转给 Mac）

struct ECGRecord: Codable {
    var at: Date
    var cls: String
    var hr: Double?
    var hz: Double?
    /// 已经降采样过的电压，单位毫伏
    var mv: [Double]

    var amp: Double {
        mv.map { abs($0) }.max() ?? 1
    }
}
