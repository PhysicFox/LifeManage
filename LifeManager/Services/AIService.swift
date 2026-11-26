import Foundation

// MARK: - 错误定义

enum AIError: LocalizedError {
    case missingKey
    case missingKeyForProvider(String)
    case requestFailed(String)
    case badResponse(String)
    case http(Int, String)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "尚未配置当前服务商的 API Key，请到「设置 → AI 设置」填写并保存。"
        case .missingKeyForProvider(let name):
            return "尚未配置\(name)的 API Key，请到「设置 → AI 设置」填写 DeepSeek 的 Key 并保存，AI 助手需要它。"
        case .requestFailed(let text):
            return text
        case .badResponse(let s):
            return "AI 返回格式异常:\(s.prefix(200))"
        case .http(let code, let body):
            return "请求失败(\(code)):\(body.prefix(300))"
        case .parseFailed(let s):
            return "无法解析 AI 返回:\(s.prefix(300))"
        }
    }
}

// MARK: - DTO

struct MealEstimate: Codable {
    var items: [FoodItem] = []
    var advice: String = ""

    private enum CodingKeys: String, CodingKey { case items, advice }

    init(items: [FoodItem] = [], advice: String = "") {
        self.items = items
        self.advice = advice
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([FoodItem].self, forKey: .items)) ?? []
        advice = (try? c.decodeIfPresent(String.self, forKey: .advice)) ?? ""
    }
}

/// AI 解析出的日程(尚未入库)
struct ParsedScheduleItem: Codable, Identifiable {
    var id = UUID()
    var title: String = ""
    /// "course" / "activity" / "other"
    var kind: String? = nil
    /// 1-7(周一=1),每周重复;为 nil 表示单次
    var weekday: Int? = nil
    /// "yyyy-MM-dd",单次日程;为 nil 表示每周重复
    var date: String? = nil
    var start: String = ""
    var end: String = ""
    var location: String? = nil
    var note: String? = nil

    private enum CodingKeys: String, CodingKey { case id, title, kind, weekday, date, start, end, location, note }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "(未命名)"
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        weekday = try? c.decodeIfPresent(Int.self, forKey: .weekday)
        date = try? c.decodeIfPresent(String.self, forKey: .date)
        start = (try? c.decodeIfPresent(String.self, forKey: .start)) ?? ""
        end = (try? c.decodeIfPresent(String.self, forKey: .end)) ?? ""
        location = try? c.decodeIfPresent(String.self, forKey: .location)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
    }

    var isRecurring: Bool { weekday != nil }

    var kindEnum: ScheduleKind {
        switch kind?.lowercased() {
        case "course": return .course
        case "activity": return .activity
        default: return .other
        }
    }

    /// 转为入库模型
    func toScheduleItem(colorHex: String) -> ScheduleItem? {
        guard !title.isEmpty else { return nil }
        guard let startMin = Self.minutes(from: start), let endMin = Self.minutes(from: end), endMin > startMin else { return nil }
        let item = ScheduleItem()
        item.title = title
        item.kind = kindEnum
        item.location = location ?? ""
        item.note = note ?? ""
        item.colorHex = colorHex
        if let wd = weekday, (1...7).contains(wd) {
            item.isRecurring = true
            item.weekday = wd
            item.startMinute = startMin
            item.endMinute = endMin
        } else if let dateStr = date, let day = AppFormat.isoDate.date(from: dateStr) {
            item.isRecurring = false
            guard let s = Calendar.current.date(atHour: startMin / 60, minute: startMin % 60, of: day),
                  let e = Calendar.current.date(atHour: endMin / 60, minute: endMin % 60, of: day) else { return nil }
            item.eventStart = s
            item.eventEnd = e
        } else {
            return nil
        }
        item.source = .aiParsed
        return item
    }

    static func minutes(from timeString: String) -> Int? {
        let parts = timeString.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }
}

struct ParsedScheduleResult: Codable {
    var items: [ParsedScheduleItem] = []

    init(items: [ParsedScheduleItem] = []) { self.items = items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([ParsedScheduleItem].self, forKey: .items)) ?? []
    }
}

// MARK: - 邮件重要性分类 DTO

struct MailClassifyInput: Codable {
    let id: Int
    let from: String
    let subject: String
    let snippet: String
}

struct MailClassifyResult: Identifiable, Codable {
    var id: Int = 0
    var level: String = "normal"   // focus / normal / ignore
    var reason: String = ""

    init(id: Int = 0, level: String = "normal", reason: String = "") {
        self.id = id
        self.level = level
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case id, level, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // id 可能被 AI 写成字符串
        if let n = try? c.decode(Int.self, forKey: .id) {
            id = n
        } else if let s = try? c.decode(String.self, forKey: .id) {
            id = Int(s.filter { $0.isNumber }) ?? 0
        }
        level = ((try? c.decodeIfPresent(String.self, forKey: .level)) ?? "normal")
        reason = ((try? c.decodeIfPresent(String.self, forKey: .reason)) ?? "")
    }
}

struct MailClassifyPayload: Codable {
    var results: [MailClassifyResult] = []

    init(results: [MailClassifyResult] = []) { self.results = results }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try? c.decodeIfPresent([MailClassifyResult].self, forKey: .results)) ?? []
    }
}

// MARK: - 本地关键词兜底分类(AI 不可用时)

enum MailRules {
    static let focusKeywords = ["作业", "考试", "答辩", "导师", "教务", "学院", "课程", "成绩", "会议", "通知", "缴费", "账单", "学费", "还款", "逾期", "截止", "学工", "辅导员"]
    static let ignoreKeywords = ["订阅", "推广", "营销", "广告", "优惠券", "秒杀", "会员活动", "退订", "促销"]

    static func classify(_ mails: [FetchedMail]) -> [String: MailClassifyResult] {
        var map: [String: MailClassifyResult] = [:]
        for mail in mails {
            let text = mail.subject + " " + mail.fromName + " " + mail.fromAddress + " " + mail.snippet
            if ignoreKeywords.contains(where: { text.contains($0) }) {
                map[mail.id] = MailClassifyResult(level: "ignore", reason: "本地规则:推广类")
            } else if focusKeywords.contains(where: { text.contains($0) }) {
                map[mail.id] = MailClassifyResult(level: "focus", reason: "本地规则:含关键事项词")
            } else {
                map[mail.id] = MailClassifyResult(level: "normal", reason: "")
            }
        }
        return map
    }
    static func resolved(_ mails: [FetchedMail], results: [MailClassifyResult]) -> [String: MailClassifyResult] {
        var map = classify(mails)
        for result in results where mails.indices.contains(result.id) && ["focus", "normal", "ignore"].contains(result.level) {
            let key = mails[result.id].id
            // 本地已确定的学业/缴费事项持续保留在重点里，AI 可补充其他重点。
            if map[key]?.level == "focus" && result.level != "focus" { continue }
            map[key] = result
        }
        return map
    }

}

enum AIProvider: String, CaseIterable, Identifiable {
    case zhipu, deepseek
    var id: String { rawValue }
    var name: String { self == .zhipu ? "智谱 GLM" : "DeepSeek" }
    var url: URL {
        URL(string: self == .zhipu
            ? "https://open.bigmodel.cn/api/paas/v4/chat/completions"
            : "https://api.deepseek.com/chat/completions")!
    }
    var keyAccount: String { self == .zhipu ? "glm-api-key" : "deepseek-api-key" }
    var textModelKey: String { self == .zhipu ? PrefKeys.aiTextModel : "ai.deepseek.textModel" }
    var visionModelKey: String { self == .zhipu ? PrefKeys.aiVisionModel : "ai.deepseek.visionModel" }
    var defaultTextModel: String { self == .zhipu ? "glm-4.7-flash" : "deepseek-flash" }
    var defaultVisionModel: String { self == .zhipu ? "glm-4.6v-flash" : "deepseek-flash" }
    static var current: AIProvider {
        AIProvider(rawValue: UserDefaults.standard.string(forKey: "ai.provider") ?? "") ?? .zhipu
    }
    func model(vision: Bool) -> String {
        let saved = UserDefaults.standard.string(forKey: vision ? visionModelKey : textModelKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // 原版随 App 下发的默认模型升级；用户自行填写的其他模型继续保留。
        if self == .zhipu && ["glm-4-flash", "glm-4.5v"].contains(saved) {
            return vision ? defaultVisionModel : defaultTextModel
        }
        return saved.isEmpty ? (vision ? defaultVisionModel : defaultTextModel) : saved
    }
}

// MARK: - 服务

/// 智谱 GLM API 客户端(OpenAI 兼容的 chat/completions 协议)
final class AIService {
    static let shared = AIService()

    static let defaultVisionModel = AIProvider.zhipu.defaultVisionModel
    static let defaultTextModel = AIProvider.zhipu.defaultTextModel

    /// 请求端点。DEBUG 构建支持启动参数 "-aiEndpoint <url>" 覆盖(自动化测试用);
    /// Release 使用所选服务商的官方端点。
    static var endpoint: URL { endpoint(for: AIProvider.current) }

    static func endpoint(for provider: AIProvider) -> URL {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-aiEndpoint"), index + 1 < args.count,
           let url = URL(string: args[index + 1]) {
            return url
        }
        if let override = UserDefaults.standard.string(forKey: "ai.endpointOverride"),
           let url = URL(string: override), !override.isEmpty {
            return url
        }
        #endif
        return provider.url
    }

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 180
        session = URLSession(configuration: config)
    }


    /// 清理复制时带入的 Bearer 前缀、引号、换行与不可见空白。
    static func normalizeKey(_ input: String) -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("bearer ") { value = String(value.dropFirst(7)) }
        return value.filter { !$0.isWhitespace && !$0.isNewline && !"\"'“”‘’\u{200B}\u{FEFF}".contains($0) }
    }

    /// 不展示原始响应体，避免代理或服务端错误回显凭据。
    static func failureDescription(status: Int, data: Data, provider: AIProvider) -> String {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = root?["error"] as? [String: Any]
        let code = error?["code"].map { String(describing: $0) } ?? ""
        let suffix = code.isEmpty ? "HTTP \(status)" : "HTTP \(status)，错误码 \(code.prefix(32))"
        let hint: String
        switch code {
        case "1113": hint = "账户余额不足，请在智谱开放平台检查按量 API 余额。编程套餐额度与通用 API 余额不同。"
        case "1211", "1221", "model_not_found": hint = "模型不存在或已下线，请检查模型名称或点「恢复默认模型」。"
        case "1315", "1311": hint = "当前 Key 或套餐不支持此模型，请使用通用 API Key 并检查模型权限。"
        default:
            switch status {
            case 401: hint = "身份验证失败，请重新复制当前服务商的完整 API Key；两家服务商的 Key 不能混用。"
            case 402: hint = "账户余额不足，请到服务商控制台充值后重试。"
            case 403: hint = "没有调用权限，请检查 Key 类型、模型权限或账户状态。"
            case 404: hint = "接口或模型不存在，请检查模型名称。"
            case 429: hint = "请求受限，请检查账户额度与余额，稍后重试。"
            case 400, 422: hint = "模型不接受此请求，请恢复默认模型后重试；图片识别需要支持视觉的模型。"
            case 500...599: hint = "服务商暂时不可用，请稍后重试。"
            default: hint = "请求失败，请稍后重试或切换服务商。"
            }
        }
        return "\(provider.name)：\(hint)（\(suffix)）"
    }

    // 一次请求固定配置快照，切换服务商不会把旧 Key 发给新服务商。
    private func chat(provider overrideProvider: AIProvider? = nil, vision: Bool = false, messages: [[String: Any]], maxTokens: Int = 2048) async throws -> String {
        let provider = overrideProvider ?? AIProvider.current
        let model = provider.model(vision: vision)
        let key = Self.normalizeKey(Keychain.loadAIKey(for: provider))
        guard !key.isEmpty else { throw AIError.missingKeyForProvider(provider.name) }
        let url = Self.endpoint(for: provider)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model, "messages": messages, "temperature": 0.2, "max_tokens": maxTokens,
            "stream": false,
        ]
        // 结构化短响应不需要思考链，避免连接测试的 token 预算全部耗在思考中。
        if provider == .deepseek || model.hasPrefix("glm-4.5") || model.hasPrefix("glm-4.6") || model.hasPrefix("glm-4.7") {
            body["thinking"] = ["type": "disabled"]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = maxTokens <= 128 ? 30 : 90
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError {
            let hint: String
            switch error.code {
            case .timedOut: hint = "连接超时，请稍后重试或切换网络。"
            case .notConnectedToInternet: hint = "网络未连接，请检查 Wi-Fi 或蜂窝网络。"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: hint = "无法连接官方接口，请检查网络或代理设置。"
            case .secureConnectionFailed, .serverCertificateUntrusted: hint = "安全连接失败，请检查设备时间和网络代理。"
            case .cancelled: throw error
            default: hint = "网络请求失败（\(error.errorCode)），请检查网络后重试。"
            }
            throw AIError.requestFailed("\(provider.name)：\(hint)")
        }
        guard let http = response as? HTTPURLResponse else { throw AIError.badResponse("无 HTTP 响应") }
        guard (200..<300).contains(http.statusCode) else {
            throw AIError.requestFailed(Self.failureDescription(status: http.statusCode, data: data, provider: provider))
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.badResponse("没有收到有效内容，请检查模型是否可用后重试。")
        }
        if choices.first?["finish_reason"] as? String == "length" {
            throw AIError.badResponse("回复被截断，请缩短输入或分批识别。")
        }
        return content
    }

    /// 从模型输出中提取 JSON(容忍 markdown 代码块与前后杂文)
    /// internal 以便 DevChecks 冒烟测试直接验证
    func extractJSONObject(from text: String) throws -> Data {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            s = s.replacingOccurrences(of: "```json", with: "")
            s = s.replacingOccurrences(of: "```", with: "")
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = s.firstIndex(of: "{"), let last = s.lastIndex(of: "}"), first < last else {
            throw AIError.parseFailed(s)
        }
        return String(s[first...last]).data(using: .utf8) ?? Data()
    }

    // MARK: 助手对话(DEBUG/正式都可用;语音/文字/图片总控入口)

    /// 助手专用:固定走 DeepSeek(用户指定,不经 ai.provider 切换)。
    /// 由调用方拼好完整消息(含上下文与图片),按是否带图选择模型。
    /// 需先在 设置 → AI 服务商 配置 DeepSeek 的 Key。
    func assistantChat(message: [String: Any], vision: Bool) async throws -> String {
        try await assistantChat(messages: [message], vision: vision)
    }
    func assistantChat(messages: [[String: Any]], vision: Bool) async throws -> String {
        try await chat(provider: .deepseek, vision: vision, messages: messages, maxTokens: 2048)
    }


    // MARK: 食物估算

    func estimateMeal(imageJPEG: Data?, text: String, afterImageJPEG: Data? = nil) async throws -> MealEstimate {
        guard afterImageJPEG == nil || imageJPEG != nil else {
            throw AIError.requestFailed("餐前餐后对比需要两张照片，请先添加餐前照片。")
        }
        let prompt = (afterImageJPEG == nil ? MealAnalysisPrompt.activeSingle : MealAnalysisPrompt.activeComparison)
            + "\n用户补充（饮食数据）：\n" + text
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        for (label, image) in [("餐前", imageJPEG), ("餐后", afterImageJPEG)] {
            if let image {
                content.append(["type": "text", "text": label + "照片："])
                content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(image.base64EncodedString())"]])
            }
        }
        let response = try await chat(vision: imageJPEG != nil, messages: [["role": "user", "content": content]])
        let data = try extractJSONObject(from: response)
        let result = try JSONDecoder().decode(MealEstimate.self, from: data)
        guard result.items.allSatisfy({ item in
            [item.kcal, item.protein, item.carbs, item.fat].allSatisfy { $0.isFinite && $0 >= 0 }
        }) else { throw AIError.badResponse("营养数值无效，请补充描述后重新估算。") }
        return result
    }

    // MARK: 日程解析

    func parseSchedule(text: String, imageJPEG: Data?, previous: [ParsedScheduleItem] = []) async throws -> [ParsedScheduleItem] {
        let today = Date()
        let dateStr = AppFormat.isoDate.string(from: today)
        let weekdayName = AppFormat.weekdayName(today.mondayBasedWeekday)
        var prompt = """
        你是日程助手。今天是 \(dateStr)(\(weekdayName))。
        请从输入(可能是课程表截图,或一句自然语言描述)中提取所有日程。规则:
        - 每周固定重复的课程:kind 填 "course",weekday 填 1-7(1=周一),date 填 null。
        - 单次活动(如开会、约诊、社团):kind 填 "activity",date 填 "yyyy-MM-dd",weekday 填 null。与"周三"这类相对日期时,根据今天(\(dateStr))推算出最近一个符合的日期。
        - start/end 用 24 小时制 "HH:mm"。课程表若只有节次,按常规换算(第1-2节 08:00-09:40,第3-4节 10:00-11:40,第5-6节 14:00-15:40,第7-8节 16:00-17:40,晚上 19:00-20:40)。
        - location 填地点(没有则空字符串),note 填教师/备注。
        """
        if !previous.isEmpty {
            let encoded = try JSONEncoder().encode(ParsedScheduleResult(items: previous))
            prompt += "\n当前待导入草稿：" + (String(data: encoded, encoding: .utf8) ?? "{}")
            prompt += "\n本轮输入是修改要求。根据草稿和输入返回修改后的完整列表，保留未被要求修改的条目；不能修改或删除已经保存的日程。若要求清空草稿，返回空 items。"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            prompt += "\n用户输入:\(trimmed)"
        }
        prompt += "\n\n只输出如下 JSON,不要任何解释、不要 markdown 代码块:\n"
        prompt += "{\"items\":[{\"title\":\"名称\",\"kind\":\"course\",\"weekday\":1,\"date\":null,\"start\":\"08:00\",\"end\":\"09:40\",\"location\":\"\",\"note\":\"\"}]}"

        let content = try await chat(vision: imageJPEG != nil, messages: [Self.userMessage(text: prompt, imageJPEG: imageJPEG)])
        let data = try extractJSONObject(from: content)
        return try JSONDecoder().decode(ParsedScheduleResult.self, from: data).items
    }

    // MARK: 连接测试

    func testConnection(vision: Bool = false) async throws -> String {
        try await chat(vision: vision, messages: [["role": "user", "content": "请只回复四个字:连接成功"]], maxTokens: 128)
    }

    // MARK: 邮件重要性分类

    /// 把邮件(发件人+主题+摘要)交给 AI,按用户标准筛出重点邮件
    func classifyEmails(_ mails: [MailClassifyInput]) async throws -> [MailClassifyResult] {
        guard !mails.isEmpty else { return [] }
        let encoder = JSONEncoder()
        let listData = try encoder.encode(mails)
        let listJSON = String(data: listData, encoding: .utf8) ?? "[]"

        let prompt = """
        你是邮件分拣助手。今天是 \(AppFormat.isoDate.string(from: Date()))。
        用户(一名在校生)的「重点」标准:
        1. 学业与事务:老师/导师/教务/学院发来的通知、作业、考试、答辩、会议邀请、工作安排。
        2. 账单与缴费:学费、水电费、信用卡账单、缴费提醒、证件办理等有时效的事项。
        其余分为 normal(普通通知、系统邮件)和 ignore(广告、营销、订阅推送、无关键接)。
        只依据给到的发件人、主题和摘要判断,摘要可能为空或不完整,不要臆造内容。
        输入(JSON 数组,id 为邮件编号，必须原样返回，不要重新编号，编号可能从 0 开始):
        \(listJSON)

        只输出如下 JSON,不要解释、不要 markdown:
        {"results":[{"id":0,"level":"focus","reason":"教务处的考试通知"},{"id":1,"level":"ignore","reason":"营销邮件"}]}
        """
        let content = try await chat(messages: [["role": "user", "content": prompt]], maxTokens: 2048)
        let data = try extractJSONObject(from: content)
        return try JSONDecoder().decode(MailClassifyPayload.self, from: data).results
    }

    // MARK: 消息构造

    static func userMessage(text: String, imageJPEG: Data?) -> [String: Any] {
        if let data = imageJPEG {
            let b64 = data.base64EncodedString()
            return [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
                    ["type": "text", "text": text],
                ],
            ]
        } else {
            return ["role": "user", "content": text]
        }
    }
}
