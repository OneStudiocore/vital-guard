import Foundation

/// 一次待分析的生命体征快照（手机推过来的原始值 + 心电图摘要）
struct VitalPacket {
    var hr: Double?
    var spo2: Double?
    var temp: Double?
    var wristDev: Double?
    var ecgClass: String?
    var ecgBPM: Double?

    init(_ pairs: [String: String]) {
        func num(_ keys: [String]) -> Double? {
            for k in keys {
                if let s = pairs[k], let v = Double(s) { return v }
            }
            return nil
        }
        hr = num(["hr", "heartrate", "bpm"])
        spo2 = num(["spo2", "o2", "oxygen"])
        temp = num(["temp", "temperature", "bodytemp"])
        wristDev = num(["wtemp", "wrist", "wristdev"])
        ecgBPM = num(["ecgbpm", "ecg_bpm"])
        ecgClass = pairs["ecg"] ?? pairs["ecgclass"] ?? pairs["ecg_class"]
    }

    var isEmpty: Bool { hr == nil && spo2 == nil && temp == nil && ecgClass == nil }
}

struct AIAnalysis: Codable {
    var verdict: String
    var level: Int
    var why: String
    var advice: String
    var model: String?
    var seconds: Double?
    var failed: Bool?

    static func failure(_ reason: String) -> AIAnalysis {
        AIAnalysis(verdict: "Mac 端没算出来", level: -1, why: reason,
                   advice: "手机端那次分析还在，先看那个", model: nil, seconds: nil, failed: true)
    }

    func jsonString() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        guard let d = try? enc.encode(self), let s = String(data: d, encoding: .utf8) else {
            return #"{"verdict":"编码失败","level":-1,"why":"","advice":""}"#
        }
        return s
    }
}

/// 先用硬规则算出结论，模型的活儿只是解释和建议——小模型不许推翻数字
struct RuleView {
    var level: Int
    var headline: String
    var facts: [String]

    static func build(_ p: VitalPacket) -> RuleView {
        var level = 0
        var facts: [String] = []
        var heads: [String] = []

        if let t = p.temp {
            if t >= 39.0 { level = max(level, 2); heads.append("体温 \(String(format: "%.1f", t))℃ 高热"); facts.append("体温 \(String(format: "%.1f", t))℃ 属于高热（≥39.0）") }
            else if t >= 38.5 { level = max(level, 2); heads.append("体温 \(String(format: "%.1f", t))℃ 高烧"); facts.append("体温 \(String(format: "%.1f", t))℃ 属于高烧（≥38.5）") }
            else if t >= 37.3 { level = max(level, 1); heads.append("体温 \(String(format: "%.1f", t))℃ 发烧"); facts.append("体温 \(String(format: "%.1f", t))℃ 属于发烧（37.3–38.4）") }
            else { facts.append("体温 \(String(format: "%.1f", t))℃ 正常") }
        }
        if let s = p.spo2 {
            if s < 92 { level = max(level, 2); heads.append("血氧 \(Int(s))% 过低"); facts.append("血氧 \(Int(s))% 过低（<92）") }
            else if s < 94 { level = max(level, 1); heads.append("血氧 \(Int(s))% 偏低"); facts.append("血氧 \(Int(s))% 偏低（<94）") }
            else { facts.append("血氧 \(Int(s))% 正常") }
        }
        if let h = p.hr, h > 0 {
            if h >= 130 { level = max(level, 2); heads.append("心率 \(Int(h)) 过快"); facts.append("静息心率 \(Int(h)) 次/分 过快（≥130）") }
            else if h >= 115 { level = max(level, 1); heads.append("心率 \(Int(h)) 偏快"); facts.append("静息心率 \(Int(h)) 次/分 偏快（≥115）") }
            else if h < 50 { level = max(level, 1); heads.append("心率 \(Int(h)) 偏慢"); facts.append("静息心率 \(Int(h)) 次/分 偏慢（<50）") }
            else { facts.append("静息心率 \(Int(h)) 次/分 正常") }
        }
        if let c = p.ecgClass, !c.isEmpty {
            let afib = c.contains("房颤") || c.lowercased().contains("afib")
            if afib { level = max(level, 2); heads.append("心电图提示房颤"); facts.append("心电图自动判读为「\(c)」，属于异常心律") }
            else if c.contains("窦性") || c.lowercased().contains("sinus") { facts.append("心电图自动判读为「\(c)」，属正常心律") }
            else { level = max(level, 1); facts.append("心电图自动判读为「\(c)」，未确认正常") }
        }

        let headline = heads.isEmpty ? "各项都在正常范围" : heads.joined(separator: "，")
        if facts.isEmpty { facts.append("这次没有拿到数据") }
        return RuleView(level: level, headline: headline, facts: facts)
    }
}

/// 调本机 Ollama 做一次短分析。模型按顺序试，第一个能用的就用。
final class OllamaAnalyzer {

    static let shared = OllamaAnalyzer()

    private let endpoint = URL(string: "http://127.0.0.1:11434/api/chat")!
    private var models = ["gemma4:e2b", "qwen2.5:0.5b", "deepseek-r1:1.5b"]
    private let lock = NSLock()
    private var busy = false

    private let systemPrompt = """
    你是夜间的生命体征观察助手，服务对象是一名正在发烧的 14 岁学生。
    用户消息里已经给出「规则算好的结论」，那些数字判断是权威的，你不许推翻、不许改数字。
    你的任务只有两个：用一句话解释这些结论意味着什么，再给一条具体、温和的下一步建议。
    不诊断疾病，不给药名和剂量。
    必须输出 JSON，字段固定为：
    {"verdict":"一句话结论，20字内，与规则结论一致","level":0或1或2,"why":"依据，40字内","advice":"接下来该做什么，40字内"}
    level 必须等于用户消息里给出的 level 数值。
    心电图那项是手表自动判读的结果（例如“窦性心律”“房颤”），不是你自己读波形。
    """

    func analyze(_ p: VitalPacket) async -> AIAnalysis {
        let rule = RuleView.build(p)

        lock.lock()
        if busy {
            lock.unlock()
            return AIAnalysis.failure("上一次分析还没结束")
        }
        busy = true
        lock.unlock()
        defer { lock.lock(); busy = false; lock.unlock() }

        let started = Date()
        for model in models {
            if let r = await call(model: model, packet: p, rule: rule) {
                var out = r
                out.model = model
                out.seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
                // 模型把大事说小了：按规则抬回来，绝不放过高烧/低血氧
                if out.level < rule.level {
                    out.level = rule.level
                    out.verdict = rule.headline
                    out.why = out.why + "（模型低估，已按规则纠正）"
                }
                return out
            }
        }
        return AIAnalysis(verdict: rule.headline, level: rule.level,
                          why: rule.facts.joined(separator: "；"),
                          advice: rule.level >= 2 ? "把家人叫醒，必要时就医" : "继续观察，多喝温水",
                          model: "规则引擎（模型没响应）", seconds: (Date().timeIntervalSince(started) * 10).rounded() / 10, failed: false)
    }

    private func userPrompt(_ p: VitalPacket, rule: RuleView) -> String {
        var parts: [String] = []
        if let hr = p.hr { parts.append("静息心率 \(Int(hr)) 次/分") }
        if let spo2 = p.spo2 { parts.append("血氧 \(Int(spo2))%") }
        if let t = p.temp { parts.append(String(format: "腋下体温 %.1f℃", t)) }
        if let w = p.wristDev { parts.append(String(format: "手腕皮温相对今晚基线 %+.1f℃", w)) }
        if let c = p.ecgClass { parts.append("最近一次心电图自动判读：\(c)") }
        if let b = p.ecgBPM { parts.append("那次心电图平均心率 \(Int(b)) 次/分") }
        if parts.isEmpty { parts.append("没有任何数据") }

        return """
        原始数据：\(parts.joined(separator: "；"))
        规则算好的结论：\(rule.headline)
        逐项判定：\(rule.facts.joined(separator: "；"))
        level = \(rule.level)
        请按这个结论解释并给建议。
        """
    }

    private func call(model: String, packet: VitalPacket, rule: RuleView) async -> AIAnalysis? {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 60

        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "format": "json",
            "think": false,
            "options": ["temperature": 0.2, "num_predict": 300, "num_ctx": 2048],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt(packet, rule: rule)]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = data

        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                  let message = obj["message"] as? [String: Any] else { return nil }
            let content = (message["content"] as? String) ?? ""
            let thinking = (message["thinking"] as? String) ?? ""
            return Self.parse(content.isEmpty ? thinking : content)
        } catch {
            return nil
        }
    }

    /// 模型偶尔会在 JSON 前后加话，这里只截第一个 { 到最后一个 }
    static func parse(_ content: String) -> AIAnalysis? {
        guard let start = content.firstIndex(of: "{"),
              let end = content.lastIndex(of: "}"),
              start < end else { return nil }
        let slice = String(content[start...end])
        guard let d = slice.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AIAnalysis.self, from: d)
    }
}
