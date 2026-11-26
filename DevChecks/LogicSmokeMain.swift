// 核心逻辑冒烟测试(不在 App target 内编译,由 run_checks.sh 驱动)
// 验证:AI 输出解析容错、日程转换、营养计算、日期工具、IMAP 解析
import Foundation
import CoreFoundation

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition {
        passed += 1
        print("✓ \(name)")
    } else {
        failed += 1
        print("✗ \(name) \(detail)")
    }
}

let ai = AIService.shared

// MARK: 1. JSON 提取容错

func extract(_ s: String) throws -> [String: Any] {
    let data = try ai.extractJSONObject(from: s)
    return try JSONSerialization.jsonObject(with: data) as! [String: Any]
}

do {
    let r = try extract(#"{"items":[]}"#)
    check("纯 JSON 提取", (r["items"] as? [Any])?.count == 0)
} catch { check("纯 JSON 提取", false, "\(error)") }

do {
    let r = try extract("```json\n{\"items\":[{\"name\":\"米饭\"}]}\n```")
    let items = r["items"] as? [Any]
    check("markdown 代码块提取", items?.count == 1)
} catch { check("markdown 代码块提取", false, "\(error)") }

do {
    let r = try extract("好的,以下是解析结果:\n{\"items\":[{\"name\":\"面条\"},{\"name\":\"鸡蛋\"}]}\n以上仅供参考")
    let items = r["items"] as? [Any]
    check("前后杂文提取", items?.count == 2)
} catch { check("前后杂文提取", false, "\(error)") }

do {
    _ = try extract("这不是 JSON")
    check("非法输入应抛错", false)
} catch {
    check("非法输入应抛错", true)
}

// MARK: 2. FoodItem 宽容解码

let decoder = JSONDecoder()

// 数字写成字符串、漏字段、多余字段
let messyJSON = """
[{"name":"米饭","portion":"一碗","kcal":"232","protein":"5","carbs":51,"fat":"0.5","extra":"忽略"},
 {"name":"宫保鸡丁","kcal":null,"protein":18}]
"""
do {
    let items = try decoder.decode([FoodItem].self, from: Data(messyJSON.utf8))
    check("宽容解码: 数量", items.count == 2)
    check("宽容解码: 字符串数字", items[0].kcal == 232 && items[0].fat == 0.5)
    check("宽容解码: 缺省字段", items[1].portion == "" && items[1].kcal == 0 && items[1].protein == 18)
    check("宽容解码: id 自动生成", items[0].id != items[1].id)
    // 回编码再解码保持稳定
    let re = try decoder.decode([FoodItem].self, from: try JSONEncoder().encode(items))
    check("FoodItem 回环稳定", re[0].kcal == 232 && re[1].name == "宫保鸡丁")
} catch { check("FoodItem 宽容解码", false, "\(error)") }

// MealEstimate 解码
do {
    let est = try decoder.decode(MealEstimate.self, from: Data(#"{"items":[{"name":"苹果","kcal":95}],"advice":"不错"}"#.utf8))
    check("MealEstimate 解码", est.items.count == 1 && est.advice == "不错")
} catch { check("MealEstimate 解码", false, "\(error)") }

// MARK: 3. 时间与日程解析

check("minutes 解析", ParsedScheduleItem.minutes(from: "08:40") == 8 * 60 + 40)
check("minutes 非法", ParsedScheduleItem.minutes(from: "25:00") == nil && ParsedScheduleItem.minutes(from: "8点") == nil)

// 每周课程
do {
    let data = Data(#"{"items":[{"title":"高等数学","kind":"course","weekday":1,"date":null,"start":"08:00","end":"09:40","location":"教1-101","note":"张老师"}]}"#.utf8)
    let result = try decoder.decode(ParsedScheduleResult.self, from: data)
    check("日程解析: 数量", result.items.count == 1)
    let item = result.items[0]
    let model = item.toScheduleItem(colorHex: "#5B8DEF")
    check("课程转模型", model != nil && model!.isRecurring && model!.weekday == 1 && model!.startMinute == 480 && model!.endMinute == 580)
    check("课程元数据", model!.location == "教1-101" && model!.kind == .course && model!.source == .aiParsed)
    // 2026-11-02 是周一
    let monday = AppFormat.isoDate.date(from: "2026-11-02")!
    let inst = model!.instance(on: monday)
    check("周一出现课程", inst != nil && inst!.start.asTimeString == "08:00")
    let sunday = monday.addingDays(6)
    check("周日不出现", model!.instance(on: sunday) == nil)
} catch { check("每周课程解析", false, "\(error)") }

// 单次活动(相对日期由提示词交给 AI,这里只验转换)
do {
    let data = Data(#"{"items":[{"title":"社团会议","kind":"activity","weekday":null,"date":"2026-11-04","start":"15:00","end":"17:00"}]}"#.utf8)
    let result = try decoder.decode(ParsedScheduleResult.self, from: data)
    let model = result.items[0].toScheduleItem(colorHex: "#F5A623")
    check("活动转模型", model != nil && !model!.isRecurring)
    let wed = AppFormat.isoDate.date(from: "2026-11-04")!
    let inst = model!.instance(on: wed)
    check("活动当天出现", inst != nil && inst!.end.asTimeString == "17:00")
    check("非当天不出现", model!.instance(on: wed.addingDays(1)) == nil)
} catch { check("单次活动解析", false, "\(error)") }

// 非法日程应被拒绝
var bad = ParsedScheduleItem()
bad.title = "坏数据"
bad.start = "abc"
bad.end = "xyz"
check("非法时间被拒绝", bad.toScheduleItem(colorHex: "#000000") == nil)

// MARK: 4. 营养计算

// 先写入个人资料(公式 BMR 需要)
UserDefaults.standard.set(UserSex.male.rawValue, forKey: PrefKeys.sex)
UserDefaults.standard.set(2000, forKey: PrefKeys.birthYear)
UserDefaults.standard.set(175.0, forKey: PrefKeys.heightCm)
UserDefaults.standard.set(70.0, forKey: PrefKeys.weightKg)

// Mifflin-St Jeor: 男性 25 岁 175cm 70kg → 10*70+6.25*175-5*25+5 = 1673.75
let bmr = NutritionEngine.bmrByFormula(sex: .male, age: 25, heightCm: 175, weightKg: 70)
check("BMR 公式(男)", abs(bmr - 1673.75) < 0.01, "得到 \(bmr)")
let bmrF = NutritionEngine.bmrByFormula(sex: .female, age: 30, heightCm: 160, weightKg: 55)
// 10*55+6.25*160-5*30-161 = 1239
check("BMR 公式(女)", abs(bmrF - 1239) < 0.01, "得到 \(bmrF)")
check("BMR 非法输入", NutritionEngine.bmrByFormula(sex: .male, age: 0, heightCm: 175, weightKg: 70) == 0)

// 汇总:Watch 数据齐全时用实测值
let meal = MealRecord()
meal.items = [
    FoodItem(name: "米饭", kcal: 232, protein: 5, carbs: 51, fat: 0.5),
    FoodItem(name: "鸡胸肉", kcal: 165, protein: 31, carbs: 0, fat: 3.6),
]
// 注:UserDefaults 跨进程持久,先显式设定目标避免残留影响
UserDefaults.standard.set(NutritionGoal.lose.rawValue, forKey: PrefKeys.goal)
let summary = NutritionEngine.summarize(meals: [meal], basalHK: 1500, activeHK: 400)
check("汇总: 摄入", abs(summary.intakeKcal - 397) < 0.01)
check("汇总: 消耗", abs(summary.totalBurnKcal - 1900) < 0.01)
check("汇总: 缺口", abs(summary.balanceKcal - (-1503)) < 0.01 && summary.balanceIsDeficit)
check("汇总: 无估算标记", !summary.isEstimated)
check("汇总: 目标=减脂-500", abs(summary.targetKcal - 1400) < 0.01, "得到 \(summary.targetKcal)")

// 无 Watch 数据 → 公式估算并打标
let est = NutritionEngine.summarize(meals: [meal], basalHK: nil, activeHK: nil)
check("汇总: 无表时打估算标", est.isEstimated && est.basalKcal > 0)

// 自定义目标优先
UserDefaults.standard.set(true, forKey: PrefKeys.customTargetEnabled)
UserDefaults.standard.set(1800.0, forKey: PrefKeys.customTargetKcal)
let custom = NutritionEngine.summarize(meals: [], basalHK: 1500, activeHK: 400)
check("自定义目标", abs(custom.targetKcal - 1800) < 0.01)
UserDefaults.standard.set(false, forKey: PrefKeys.customTargetEnabled)
UserDefaults.standard.removeObject(forKey: PrefKeys.customTargetKcal)

// 安全下限 1200
UserDefaults.standard.set(NutritionGoal.lose.rawValue, forKey: PrefKeys.goal)
let floorCase = NutritionEngine.summarize(meals: [], basalHK: 1000, activeHK: 50)
check("目标安全下限", floorCase.targetKcal >= 1200)
UserDefaults.standard.set(NutritionGoal.maintain.rawValue, forKey: PrefKeys.goal)

// 当天(未结束)的全天估算按已过比例折算;完整天不折算;HealthKit 实测值不折算
let txSavedSource = UserDefaults.standard.integer(forKey: PrefKeys.bmrSource)
let txSavedMeasured = UserDefaults.standard.object(forKey: PrefKeys.measuredBMR)
UserDefaults.standard.set(1, forKey: PrefKeys.bmrSource)
UserDefaults.standard.removeObject(forKey: PrefKeys.measuredBMR)
let fullDay = NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: nil)
let partialDay = NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: nil, dayProgress: 0.1)
check("当天估算按比例折算", partialDay.basalKcal < fullDay.basalKcal * 0.2 && partialDay.totalBurnKcal < fullDay.totalBurnKcal * 0.2, "progress=0.1 不得显示全天预估")
UserDefaults.standard.set(0, forKey: PrefKeys.bmrSource)
let realHK = NutritionEngine.summarize(meals: [], basalHK: 500, activeHK: 80, dayProgress: 0.01)
check("HealthKit 实测值不折算", realHK.basalKcal == 500 && realHK.activeKcal == 80)
UserDefaults.standard.set(txSavedSource, forKey: PrefKeys.bmrSource)
if let txSavedMeasured { UserDefaults.standard.set(txSavedMeasured, forKey: PrefKeys.measuredBMR) } else { UserDefaults.standard.removeObject(forKey: PrefKeys.measuredBMR) }

// MARK: 5. 日期工具

let fmt = DateFormatter()
fmt.dateFormat = "yyyy-MM-dd"
let nov1 = fmt.date(from: "2026-11-01")!   // 周日
let nov2 = fmt.date(from: "2026-11-02")!   // 周一
check("2026-11-01 是周日", nov1.mondayBasedWeekday == 7)
check("2026-11-02 是周一", nov2.mondayBasedWeekday == 1)
let oct26 = fmt.date(from: "2026-10-26")! // 上一个周一
check("周日起点归到上周一", Calendar.current.isDate(nov1.startOfWeek, inSameDayAs: oct26))
check("周一起点即当天", Calendar.current.isDate(nov2.startOfWeek, inSameDayAs: nov2))
check("分钟文本", (8 * 60 + 5).asClockText == "08:05" && (23 * 60 + 59).asClockText == "23:59")
check("分钟取模回绕", (24 * 60 + 30).asClockText == "00:30")
check("星期名", AppFormat.weekdayName(1) == "周一" && AppFormat.weekdayName(7) == "周日")

// MARK: 6. IMAP 解析

// SEARCH 响应
let searchReply = Data("* SEARCH 2 5 12\r\nLM001 OK SEARCH done\r\n".utf8)
check("SEARCH UID 解析", IMAPParser.parseSearchUIDs(searchReply) == [2, 5, 12])

// 构造一条带 literal 的 FETCH 响应(literal 内嵌伪 tag 行)
let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0631))) // GB18030
let subjectEncoded = "=?gbk?B?\(Data("考试通知".data(using: gbkEncoding)!).base64EncodedString())?="
let bodyBase64 = Data("请于周五前提交实验报告".data(using: gbkEncoding)!).base64EncodedString()
let mimePart = "--BOUND\r\nContent-Type: text/plain; charset=gbk\r\nContent-Transfer-Encoding: base64\r\n\r\n\(bodyBase64)\r\n--BOUND--\r\nLM999 OK FAKE"
let literalCount = Data(mimePart.utf8).count
let fetchLine = "* 3 FETCH (UID 37 FLAGS (\\Seen) INTERNALDATE \"03-Nov-2026 14:02:31 +0800\" ENVELOPE (\"Mon, 2 Nov 2026 10:00:00 +0800\" \"\(subjectEncoded)\" ((\"教务处\" NIL \"jwc\" \"stu.edu.cn\")) NIL NIL NIL NIL NIL NIL \"<abc@x>\") BODY[TEXT]<0> {\(literalCount)}\r\n"
let fullFetch = Data((fetchLine + mimePart + ")\r\nLM001 OK done\r\n").utf8)

if let (line1, isTag1, consumed1) = IMAPParser.nextLine(from: fullFetch) {
    check("literal 不被误判为 tag 行", !isTag1)
    check("literal 完整并入逻辑行", String(decoding: line1, as: UTF8.self).contains("LM999 OK FAKE"))
    let rest = Data(fullFetch.dropFirst(consumed1))
    if let (line2, isTag2, _) = IMAPParser.nextLine(from: rest) {
        check("literal 后正确识别 tag 行", isTag2 && String(decoding: line2, as: UTF8.self).hasPrefix("LM001"))
    } else {
        check("literal 后正确识别 tag 行", false)
    }
} else {
    check("literal 解析", false, "未取到逻辑行")
}

let mails = IMAPParser.parseFetchResponse(fullFetch, accountID: UUID(), accountName: "测试")
check("FETCH 解析: 数量", mails.count == 1, "得到 \(mails.count)")
if let mail = mails.first {
    check("FETCH 解析: UID 与已读标记", mail.uid == 37 && mail.isSeen)
    check("FETCH 解析: GBK 编码主题", mail.subject == "考试通知", "得到 \(mail.subject)")
    check("FETCH 解析: 发件人", mail.fromAddress == "jwc@stu.edu.cn" && mail.fromName == "教务处")
    check("FETCH 解析: GBK base64 摘要", mail.snippet.contains("请于周五前提交实验报告"), "得到 \(mail.snippet)")
    check("FETCH 解析: 时间", mail.date != nil)
}

// RFC 2047
check("RFC2047 B 编码(GBK)", IMAPParser.decodeRFC2047(subjectEncoded) == "考试通知")
let qWord = "=?utf-8?Q?Hello_?=" + " =?utf-8?Q?=E4=BD=A0=E5=A5=BD?="
check("RFC2047 Q 编码与相邻词拼接", IMAPParser.decodeRFC2047(qWord) == "Hello 你好", "得到 \(IMAPParser.decodeRFC2047(qWord))")
check("纯文本不做无谓转码", IMAPParser.decodeRFC2047("普通主题") == "普通主题")

// 纯文本单部分摘要
let singlePart = "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n报告已收到,请查收。"
check("纯文本摘要", IMAPParser.extractPlainText(singlePart).contains("报告已收到"))

// INTERNALDATE
check("INTERNALDATE 解析", IMAPParser.parseInternalDate("03-Nov-2026 14:02:31 +0800") != nil)

// 分类结果宽容解码(id 为字符串)
do {
    let mr = try decoder.decode(MailClassifyResult.self, from: Data(#"{"id":"3","level":"focus","reason":"教务通知"}"#.utf8))
    check("分类结果宽容解码", mr.id == 3 && mr.level == "focus" && mr.reason == "教务通知")
} catch { check("分类结果宽容解码", false, "\(error)") }

// 本地关键词兜底
let m1 = FetchedMail(accountID: UUID(), accountName: "t", uid: 1, messageID: "", fromName: "教务处", fromAddress: "jwc@x.edu.cn", subject: "缴费通知", date: nil, isSeen: false, snippet: "")
let m2 = FetchedMail(accountID: UUID(), accountName: "t", uid: 2, messageID: "", fromName: "某商城", fromAddress: "ads@m.cn", subject: "周末特惠优惠券", date: nil, isSeen: false, snippet: "")
let cmap = MailRules.classify([m1, m2])
check("本地兜底分类", cmap[m1.id]?.level == "focus" && cmap[m2.id]?.level == "ignore")

// MARK: 7. MIME 摘要边界

// 无空行分隔的畸形输入(曾导致数组越界风险)
let noBlank = "Content-Type: text/plain\r\nContent-Transfer-Encoding: 8bit\r\n这是没有空行分隔的正文"
let noBlankResult = IMAPParser.extractPlainText(noBlank)
check("MIME 无空行不越界", !noBlankResult.isEmpty, "得到 '\(noBlankResult)'")
check("MIME 空输入安全", IMAPParser.extractPlainText("") == "" && IMAPParser.extractPlainText("   \r\n  ") == "")

// MARK: 8. 通知规格

let testMed = Medication()
testMed.name = "维生素D"
testMed.dosage = "1粒"
testMed.timesMinutes = [480, 1200]
let specs = MedicationSpecs.specs(for: testMed)
check("通知规格: 数量", specs.count == 2)
check("通知规格: 时间换算", specs[0].hour == 8 && specs[0].minute == 0 && specs[1].hour == 20)
check("通知规格: 标识符", specs[0].identifier.hasPrefix("med-") && specs[0].identifier != specs[1].identifier)
check("通知规格: 内容", specs[0].body.contains("维生素D") && specs[0].body.contains("1粒"))
testMed.isActive = false
check("通知规格: 停用无提醒", MedicationSpecs.specs(for: testMed).isEmpty)
let unnamed = Medication()
unnamed.timesMinutes = [600]
check("通知规格: 无名药物不生成", MedicationSpecs.specs(for: unnamed).isEmpty)

// MARK: 自定周期回归（跨日、截止日与夏令时）

let anchorDay = AppFormat.isoDate.date(from: "2026-11-02")!
let cycleMed = Medication()
cycleMed.name = "周期药物"
cycleMed.timesMinutes = [480, 480, -1, 1440, 1200]
cycleMed.startDate = anchorDay
cycleMed.cycle = .interval
cycleMed.intervalDays = 2
check("周期: 起始日服药", cycleMed.isScheduled(on: anchorDay))
check("周期: 间隔日不服药", !cycleMed.isScheduled(on: anchorDay.addingDays(1)))
check("周期: 第二次服药", cycleMed.isScheduled(on: anchorDay.addingDays(2)))
check("周期: 开始前无药", !cycleMed.isScheduled(on: anchorDay.addingDays(-1)))
check("周期: 时间去重与校验", cycleMed.sortedTimes == [480, 1200])
cycleMed.endDate = anchorDay.addingDays(4)
check("疗程: 截止当天包括", cycleMed.isScheduled(on: anchorDay.addingDays(4)))
check("疗程: 截止之后排除", !cycleMed.isScheduled(on: anchorDay.addingDays(6)))
let intervalSpecs = MedicationSpecs.specs(for: cycleMed, now: anchorDay.addingMinutes(9 * 60))
check("周期通知: 仅未来服药时点", intervalSpecs.count == 5 && intervalSpecs.allSatisfy { !$0.repeats && $0.scheduledAt! > anchorDay.addingMinutes(9 * 60) })
check("周期通知: 标识含日期且唯一", Set(intervalSpecs.map(\.identifier)).count == intervalSpecs.count)
check("周期通知: 保存准确计划日期", intervalSpecs.first?.scheduledAt == anchorDay.addingMinutes(20 * 60))
cycleMed.cycle = .weekdays
cycleMed.weekdays = [1, 5]
cycleMed.endDate = nil
check("每周: 周一和周五", cycleMed.isScheduled(on: anchorDay) && cycleMed.isScheduled(on: anchorDay.addingDays(4)) && !cycleMed.isScheduled(on: anchorDay.addingDays(1)))
let weeklySpecs = MedicationSpecs.specs(for: cycleMed, now: anchorDay)
check("每周通知: 使用正确系统星期", weeklySpecs.count == 4 && Set(weeklySpecs.compactMap(\.weekday)) == [2, 6] && weeklySpecs.allSatisfy(\.repeats))
cycleMed.weekdays = []
check("每周: 未选星期不生成", MedicationSpecs.specs(for: cycleMed, now: anchorDay).isEmpty)
cycleMed.cycle = .daily
cycleMed.startDate = anchorDay.addingDays(10)
let future = MedicationSpecs.specs(for: cycleMed, now: anchorDay, limit: 3)
check("未来开始: 不提前重复提醒", future.count == 3 && future.allSatisfy { !$0.repeats && $0.scheduledAt! >= anchorDay.addingDays(10) })
var dstCalendar = Calendar(identifier: .gregorian)
dstCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
let dstStart = dstCalendar.date(from: DateComponents(year: 2026, month: 10, day: 31))!
cycleMed.cycle = .interval
cycleMed.startDate = dstStart
cycleMed.endDate = nil
cycleMed.intervalDays = 2
let dstDate = dstCalendar.date(byAdding: .day, value: 2, to: dstStart)!
check("周期: 夏令时按日历天计算", cycleMed.isScheduled(on: dstDate, calendar: dstCalendar) && !cycleMed.isScheduled(on: dstCalendar.date(byAdding: .day, value: 1, to: dstStart)!, calendar: dstCalendar))

// MARK: AI 连接与能量来源回归
check("Key 清理: 前缀换行引号", AIService.normalizeKey("  Bearer \"sk-test\n123\" \n") == "sk-test123")
check("AI: 官方端点隔离", AIProvider.zhipu.url.host == "open.bigmodel.cn" && AIProvider.deepseek.url.host == "api.deepseek.com")
check("AI: 两家模型与钥匙串隔离", AIProvider.zhipu.keyAccount != AIProvider.deepseek.keyAccount && AIProvider.zhipu.textModelKey != AIProvider.deepseek.textModelKey)
let insufficient = AIService.failureDescription(status: 429, data: Data(#"{"error":{"code":"1113","message":"SECRET"}}"#.utf8), provider: .zhipu)
check("AI: 区分余额与频率并隐藏原响应", insufficient.contains("余额") && !insufficient.contains("SECRET"))
let zeroActive = NutritionEngine.summarize(meals: [], basalHK: 1500, activeHK: 0)
check("能量: 真实零活动不套用全天估算", zeroActive.activeKcal == 0 && !zeroActive.activeEstimated)
let missingActive = NutritionEngine.summarize(meals: [], basalHK: 1500, activeHK: nil)
check("能量: 缺失活动来源单独标记", missingActive.activeEstimated && !missingActive.basalEstimated)

// 热量估算提示词可编辑:自定义生效、空白回退默认、输出行固定拼接、恢复默认
let promptSavedSingle = UserDefaults.standard.string(forKey: MealAnalysisPrompt.singleKey)
let promptSavedComparison = UserDefaults.standard.string(forKey: MealAnalysisPrompt.comparisonKey)
MealAnalysisPrompt.save("提高估算权重，宁高勿低，按中式烹饪足量估油。", forKey: MealAnalysisPrompt.singleKey)
check("提示词: 自定义规则生效且输出行固定", MealAnalysisPrompt.activeSingle.hasPrefix("提高估算权重，宁高勿低") && MealAnalysisPrompt.activeSingle.contains("只输出 JSON") && MealAnalysisPrompt.activeSingle.hasSuffix(MealAnalysisPrompt.singleOutputLine))
MealAnalysisPrompt.save("   \n  ", forKey: MealAnalysisPrompt.singleKey)
check("提示词: 空白回退默认", MealAnalysisPrompt.activeSingle == MealAnalysisPrompt.defaultSingle + MealAnalysisPrompt.jsonTail + MealAnalysisPrompt.singleOutputLine)
MealAnalysisPrompt.save("对照估算规则自定义版。", forKey: MealAnalysisPrompt.comparisonKey)
check("提示词: 对比场景独立存储", MealAnalysisPrompt.activeComparison.hasPrefix("对照估算规则自定义版。") && MealAnalysisPrompt.activeSingle.hasPrefix("   \n  ") == false && MealAnalysisPrompt.activeSingle.hasPrefix(MealAnalysisPrompt.defaultSingle))
MealAnalysisPrompt.reset(forKey: MealAnalysisPrompt.singleKey)
MealAnalysisPrompt.reset(forKey: MealAnalysisPrompt.comparisonKey)
check("提示词: 恢复默认", MealAnalysisPrompt.activeSingle == MealAnalysisPrompt.defaultSingle + MealAnalysisPrompt.jsonTail + MealAnalysisPrompt.singleOutputLine && MealAnalysisPrompt.activeComparison == MealAnalysisPrompt.defaultComparison + MealAnalysisPrompt.jsonTail + MealAnalysisPrompt.comparisonOutputLine)
if let promptSavedSingle { UserDefaults.standard.set(promptSavedSingle, forKey: MealAnalysisPrompt.singleKey) }
if let promptSavedComparison { UserDefaults.standard.set(promptSavedComparison, forKey: MealAnalysisPrompt.comparisonKey) }

// 助手编辑类操作(15-17)与全确认层
check("助手: 全部操作走确认层", !AssistantActionPolicy.isAutoExecutable("add_schedule") && !AssistantActionPolicy.isAutoExecutable("take_medication") && !AssistantActionPolicy.isAutoExecutable("set_goal"))
func updMedOp(_ targetID: String, times: [String] = [], repeatRule: String = "") -> AssistantOperation {
    var o = AssistantOperation(type: "update_medication"); o.targetID = targetID; o.times = times; o.repeatRule = repeatRule; return o
}
let updMed = Medication(); updMed.name = "逻辑测试药"; updMed.timesMinutes = [480]; updMed.cycleRaw = MedicationCycle.daily.rawValue; updMed.intervalDays = 2
let updMedOK = try? AssistantActionPolicy.prepare(updMedOp(updMed.id.uuidString, times: ["09:30"], repeatRule: "interval"), userText: "逻辑测试药改成九点半，隔天一次", schedules: [], medications: [updMed], logs: [])
check("助手: update_medication 有效修改", updMedOK?.summary.contains("每隔 2 天") == true && updMedOK?.summary.contains("09:30") == true)
var blockedUpdMed = false
do { _ = try AssistantActionPolicy.prepare(updMedOp(updMed.id.uuidString), userText: "改药", schedules: [], medications: [updMed], logs: []) } catch { blockedUpdMed = true }
check("助手: update_medication 名称不符拒绝", blockedUpdMed)
let updMealOld = MealRecord(); updMealOld.date = Date(); updMealOld.mealType = .lunch
updMealOld.items = [FoodItem(name: "旧饭", kcal: 500, protein: 10, carbs: 60, fat: 10)]
var updMealOp = AssistantOperation(type: "update_meal"); updMealOp.targetID = updMealOld.id.uuidString
updMealOp.foods = [AssistantFood(name: "新饭", kcal: 700, protein: 20, carbs: 80, fat: 15, portion: "一碗")]
let updMealOK = try? AssistantActionPolicy.prepare(updMealOp, userText: "把那餐改成新饭 700 千卡", schedules: [], medications: [], logs: [], meals: [updMealOld])
check("助手: update_meal 替换明细", updMealOK?.summary.contains("新饭 700千卡") == true && updMealOK?.summary.contains("合计 700") == true)
var blockedUpdMeal = false
do { updMealOp.foods = []; _ = try AssistantActionPolicy.prepare(updMealOp, userText: "把那餐改成新饭", schedules: [], medications: [], logs: [], meals: [updMealOld]) } catch { blockedUpdMeal = true }
check("助手: update_meal 无变化拒绝", blockedUpdMeal)
let updPlanOld = ScheduleItem(); updPlanOld.title = "逻辑测试计划"; updPlanOld.isPlan = true
updPlanOld.planScopeRaw = 0; updPlanOld.planRepeatRaw = 1; updPlanOld.planAnchorDate = Date().startOfDay
updPlanOld.planHasTime = true; updPlanOld.startMinute = 480; updPlanOld.endMinute = 540
var updPlanOp = AssistantOperation(type: "update_plan"); updPlanOp.targetID = updPlanOld.id.uuidString
updPlanOp.start = "20:00"; updPlanOp.end = "21:00"
let updPlanOK = try? AssistantActionPolicy.prepare(updPlanOp, userText: "把逻辑测试计划改到晚上8点", schedules: [updPlanOld], medications: [], logs: [])
check("助手: update_plan 改时段整组生效", updPlanOK?.summary.contains("20:00–21:00") == true && updPlanOK?.summary.contains("整组生效") == true)
var blockedUpdPlan = false
do { _ = try AssistantActionPolicy.prepare(updPlanOp, userText: "改计划", schedules: [updPlanOld], medications: [], logs: []) } catch { blockedUpdPlan = true }
check("助手: update_plan 名称不符拒绝", blockedUpdPlan)

let oldTextModel = UserDefaults.standard.object(forKey: PrefKeys.aiTextModel)
let oldVisionModel = UserDefaults.standard.object(forKey: PrefKeys.aiVisionModel)
UserDefaults.standard.set("glm-4-flash", forKey: PrefKeys.aiTextModel)
UserDefaults.standard.set("glm-4.5v", forKey: PrefKeys.aiVisionModel)
check("AI: 旧默认模型迁移", AIProvider.zhipu.model(vision: false) == "glm-4.7-flash" && AIProvider.zhipu.model(vision: true) == "glm-4.6v-flash")
if let oldTextModel { UserDefaults.standard.set(oldTextModel, forKey: PrefKeys.aiTextModel) } else { UserDefaults.standard.removeObject(forKey: PrefKeys.aiTextModel) }
if let oldVisionModel { UserDefaults.standard.set(oldVisionModel, forKey: PrefKeys.aiVisionModel) } else { UserDefaults.standard.removeObject(forKey: PrefKeys.aiVisionModel) }

let fallBackDay = dstCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
let clockEight = dstCalendar.date(atMinutesFromMidnight: 480, of: fallBackDay)!
check("服药时点: 夏令时切换后仍为本地 08 点", dstCalendar.component(.hour, from: clockEight) == 8)

// MARK: 自定义营养、实测 BMR、刷新保留回归
let ud2 = UserDefaults.standard
ud2.set(2, forKey: PrefKeys.bmrSource)
ud2.set(1550.5, forKey: PrefKeys.measuredBMR)
ud2.set(ActivityLevel.moderate.rawValue, forKey: PrefKeys.activityLevel)
let hospital = NutritionEngine.summarize(meals: [], basalHK: 2400, activeHK: 300)
check("实测 BMR: 优先于手表", abs(hospital.basalKcal - 1550.5) < 0.001 && hospital.basalMeasured && !hospital.basalEstimated)
check("实测 BMR: 消耗相加不重复计算", abs(hospital.totalBurnKcal - 1850.5) < 0.001)
let measuredFallback = NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: nil)
check("实测 BMR: 无活动数据时估算也用实测值", abs(measuredFallback.activeKcal - 1550.5 * 0.55) < 0.001)
ud2.set(-1.0, forKey: PrefKeys.measuredBMR)
let invalidBMR = NutritionEngine.summarize(meals: [], basalHK: nil, activeHK: 0)
check("实测 BMR: 无效数据回退公式", invalidBMR.basalKcal > 0 && !invalidBMR.basalMeasured && invalidBMR.basalEstimated)
ud2.set(0, forKey: PrefKeys.bmrSource)
let healthAgain = NutritionEngine.summarize(meals: [], basalHK: 1600, activeHK: 0)
check("BMR: 切回健康来源", healthAgain.basalKcal == 1600 && !healthAgain.basalMeasured)
ud2.set(true, forKey: PrefKeys.customMacrosEnabled)
ud2.set(120.5, forKey: PrefKeys.proteinTarget)
ud2.set(210.0, forKey: PrefKeys.carbsTarget)
ud2.set(65.0, forKey: PrefKeys.fatTarget)
let macro = NutritionEngine.macroTargets(for: 1800)
check("营养目标: 三项独立自定义", macro.protein == 120.5 && macro.carbs == 210 && macro.fat == 65)
check("营养目标: 折算热量", abs(macro.kcal - 1907) < 0.001)
ud2.set(0.0, forKey: PrefKeys.proteinTarget)
check("营养目标: 零克有效", NutritionEngine.macroTargets(for: 1800).protein == 0)
ud2.set(-3.0, forKey: PrefKeys.proteinTarget)
check("营养目标: 无效克数回退", NutritionEngine.macroTargets(for: 1800).protein == 112.5)
ud2.set(false, forKey: PrefKeys.customMacrosEnabled)
check("营养目标: 关闭自定义恢复比例", NutritionEngine.macroTargets(for: 2000).protein == 125)
check("小数营养目标不会被截成整数", (120.2).smartText == "120.2")
let inboxA = UUID(), inboxB = UUID()
func fixtureMail(_ account: UUID, _ uid: Int, _ subject: String) -> FetchedMail {
    FetchedMail(accountID: account, accountName: "测试", uid: uid, messageID: "", fromName: "教务处", fromAddress: "test@example.invalid", subject: subject, date: nil, isSeen: false, snippet: "")
}
let previousMail = [fixtureMail(inboxA, 1, "学费通知"), fixtureMail(inboxB, 1, "普通邮件")]
let retained = MailInboxState.merging(previous: previousMail, fetched: [], successfulAccounts: [], activeAccounts: [inboxA, inboxB])
check("邮件: 失败或取消不清空旧邮件", retained.count == 2)
let emptySuccess = MailInboxState.merging(previous: previousMail, fetched: [], successfulAccounts: [inboxA], activeAccounts: [inboxA, inboxB])
check("邮件: 成功返回空结果才清除该账号旧结果", emptySuccess.count == 1 && emptySuccess[0].accountID == inboxB)
let removedAccount = MailInboxState.merging(previous: previousMail, fetched: [], successfulAccounts: [], activeAccounts: [inboxA])
check("邮件: 删除账号后清理该账号结果", removedAccount.count == 1 && removedAccount[0].accountID == inboxA)
let refreshed = MailInboxState.merging(previous: previousMail, fetched: [fixtureMail(inboxA, 2, "课程安排")], successfulAccounts: [inboxA], activeAccounts: [inboxA, inboxB])
check("邮件: 仅替换成功账号并保留其他账号", refreshed.count == 2 && refreshed.contains { $0.accountID == inboxA && $0.uid == 2 })
let safeMap = MailRules.resolved(previousMail, results: [MailClassifyResult(id: -1, level: "focus"), MailClassifyResult(id: 99, level: "focus"), MailClassifyResult(id: 0, level: "normal")])
check("邮件: AI 负数和越界编号安全", safeMap.count == 2)
check("邮件: AI 遗漏或降级时本地重点保留", safeMap[previousMail[0].id]?.level == "focus")

// MARK: 餐食花费与安全清理
check("价格: 12.30 元保存为 1230 分", MealPrice.cents(from: "12.30") == 1230)
check("价格: 零元有效", MealPrice.cents(from: "0") == 0)
check("价格: 小数不丢精度", MealPrice.cents(from: "0.29") == 29)
check("价格: 超过两位小数拒绝", MealPrice.cents(from: "1.234") == nil)
check("价格: 负数与非法输入拒绝", MealPrice.cents(from: "-1") == nil && MealPrice.cents(from: "nan") == nil && MealPrice.cents(from: "12元") == nil)
check("价格: 未填写与零元可区分", MealPrice.cents(from: "") == nil)
let cleanupRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mydays-cleanup-" + UUID().uuidString)
let cleanupCache = cleanupRoot.appendingPathComponent("Caches"), cleanupPhotos = cleanupRoot.appendingPathComponent("Meals")
try FileManager.default.createDirectory(at: cleanupCache, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: cleanupPhotos, withIntermediateDirectories: true)
let permanent = cleanupPhotos.appendingPathComponent("before.jpg"), afterPermanent = cleanupPhotos.appendingPathComponent("after.jpg")
let orphan = cleanupPhotos.appendingPathComponent("orphan.jpg"), recent = cleanupPhotos.appendingPathComponent("pending.jpg")
let outside = cleanupRoot.appendingPathComponent("database.store"), cached = cleanupCache.appendingPathComponent("cached")
for file in [permanent, afterPermanent, orphan, recent, outside, cached] { try Data(repeating: 1, count: 32).write(to: file) }
for file in [permanent, afterPermanent, orphan] { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-172800)], ofItemAtPath: file.path) }
let previewCleanup = StorageCleanup.process(cache: cleanupCache, photos: cleanupPhotos, references: ["before.jpg", "after.jpg"], clear: false)
check("缓存: 预览不删除文件", FileManager.default.fileExists(atPath: orphan.path) && previewCleanup.reclaimable == 64)
let actualCleanup = StorageCleanup.process(cache: cleanupCache, photos: cleanupPhotos, references: ["before.jpg", "after.jpg"], clear: true)
check("缓存: 仅清可再生缓存和旧残留", actualCleanup.reclaimable == 64 && !FileManager.default.fileExists(atPath: orphan.path) && !FileManager.default.fileExists(atPath: cached.path))
check("缓存: 餐前餐后附件均保留", FileManager.default.fileExists(atPath: permanent.path) && FileManager.default.fileExists(atPath: afterPermanent.path))
check("缓存: 正在保存的近期文件保留", FileManager.default.fileExists(atPath: recent.path))
check("缓存: 数据库范围不触及", FileManager.default.fileExists(atPath: outside.path))
let repeatCleanup = StorageCleanup.process(cache: cleanupCache, photos: cleanupPhotos, references: ["before.jpg", "after.jpg"], clear: true)
check("缓存: 再次清理幂等", repeatCleanup.reclaimable == 0 && repeatCleanup.failures == 0)
try FileManager.default.removeItem(at: cleanupRoot)


// MARK: 11. 助手意图解析

do {
    let json = "{\"reply\":\"好的,已为你创建日程\",\"operations\":[{\"type\":\"add_schedule\",\"title\":\"社团例会\",\"date\":\"2026-11-06\",\"start\":\"15:00\",\"end\":\"17:00\",\"location\":\"活动中心\"},{\"type\":\"take_medication\",\"title\":\"维生素D\",\"time\":\"20:00\"}]}"
    let reply = try decoder.decode(AssistantReply.self, from: Data(json.utf8))
    check("助手: 双操作解析", reply.operations.count == 2 && reply.reply.contains("创建"))
    check("助手: 操作字段", reply.operations[0].type == "add_schedule" && reply.operations[0].start == "15:00" && reply.operations[1].time == "20:00")
} catch { check("助手意图解析", false, "\(error)") }

do {
    let json = "{\"reply\":\"明天没有日程\",\"operations\":[]}"
    let reply = try decoder.decode(AssistantReply.self, from: Data(json.utf8))
    check("助手: 纯问答无操作", reply.operations.isEmpty && reply.reply.contains("明天"))
} catch { check("助手纯问答", false, "\(error)") }



// MARK: 12. 学期周次与跳过日期

do {
    let sem = AppFormat.isoDate.date(from: "2026-09-07")! // 第 1 周周一
    ScheduleItem.setSemesterStart(sem)
    check("周次: 第1周", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-08")!, semesterStart: sem) == 1)
    check("周次: 第9周(11/2)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-02")!, semesterStart: sem) == 9)
    check("周次: 第12周(11/23)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-23")!, semesterStart: sem) == 12)
    check("周次: 第13周(11/30)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-30")!, semesterStart: sem) == 13)
    check("周次: 早于学期为 nil", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-01")!, semesterStart: sem) == nil)

    // 周次范围过滤:第 9-12 周周一 8:00 的课
    let course = ScheduleItem()
    course.title = "第9-12周的课"
    course.isRecurring = true
    course.weekday = 1
    course.startMinute = 480
    course.endMinute = 580
    course.weekRangeEnabled = true
    course.weekStart = 9
    course.weekEnd = 12

    let inRange = AppFormat.isoDate.date(from: "2026-11-02")!   // 第9周周一
    let outOfRange = AppFormat.isoDate.date(from: "2026-11-30")! // 第13周周一
    check("周次: 范围内出现", course.instance(on: inRange) != nil)
    check("周次: 范围外不出现", course.instance(on: outOfRange) == nil)

    // 单次跳过
    course.skipDates = [inRange.startOfDay]
    check("周次: 跳过日期生效", course.instance(on: inRange) == nil)
    course.skipDates = []

    // 未设学期起点:宽容显示
    UserDefaults.standard.removeObject(forKey: "schedule.semesterStart")
    check("周次: 无学期起点时宽容显示", course.instance(on: inRange) != nil)
    ScheduleItem.setSemesterStart(sem)
} catch {
    check("学期周次", false, "\(error)")
}

// MARK: 结果

// MARK: 结果


// MARK: 12. 学期周次与跳过日期

do {
    let sem = AppFormat.isoDate.date(from: "2026-09-07")! // 第 1 周周一
    ScheduleItem.setSemesterStart(sem)
    check("周次: 第1周", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-08")!, semesterStart: sem) == 1)
    check("周次: 第9周(11/2)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-02")!, semesterStart: sem) == 9)
    check("周次: 第12周(11/23)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-23")!, semesterStart: sem) == 12)
    check("周次: 第13周(11/30)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-30")!, semesterStart: sem) == 13)
    check("周次: 早于学期为 nil", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-01")!, semesterStart: sem) == nil)

    // 周次范围过滤:第 9-12 周周一 8:00 的课
    let course = ScheduleItem()
    course.title = "第9-12周的课"
    course.isRecurring = true
    course.weekday = 1
    course.startMinute = 480
    course.endMinute = 580
    course.weekRangeEnabled = true
    course.weekStart = 9
    course.weekEnd = 12

    let inRange = AppFormat.isoDate.date(from: "2026-11-02")!   // 第9周周一
    let outOfRange = AppFormat.isoDate.date(from: "2026-11-30")! // 第13周周一
    check("周次: 范围内出现", course.instance(on: inRange) != nil)
    check("周次: 范围外不出现", course.instance(on: outOfRange) == nil)

    // 单次跳过
    course.skipDates = [inRange.startOfDay]
    check("周次: 跳过日期生效", course.instance(on: inRange) == nil)
    course.skipDates = []

    // 未设学期起点:宽容显示
    UserDefaults.standard.removeObject(forKey: "schedule.semesterStart")
    check("周次: 无学期起点时宽容显示", course.instance(on: inRange) != nil)
    ScheduleItem.setSemesterStart(sem)
} catch {
    check("学期周次", false, "\(error)")
}

// MARK: 结果

// MARK: 结果


// MARK: 11. 助手意图解析

do {
    let json = "{\"reply\":\"好的,已为你创建日程\",\"operations\":[{\"type\":\"add_schedule\",\"title\":\"社团例会\",\"date\":\"2026-11-06\",\"start\":\"15:00\",\"end\":\"17:00\",\"location\":\"活动中心\"},{\"type\":\"take_medication\",\"title\":\"维生素D\",\"time\":\"20:00\"}]}"
    let reply = try decoder.decode(AssistantReply.self, from: Data(json.utf8))
    check("助手: 双操作解析", reply.operations.count == 2 && reply.reply.contains("创建"))
    check("助手: 操作字段", reply.operations[0].type == "add_schedule" && reply.operations[0].start == "15:00" && reply.operations[1].time == "20:00")
} catch { check("助手意图解析", false, "\(error)") }

do {
    let json = "{\"reply\":\"明天没有日程\",\"operations\":[]}"
    let reply = try decoder.decode(AssistantReply.self, from: Data(json.utf8))
    check("助手: 纯问答无操作", reply.operations.isEmpty && reply.reply.contains("明天"))
} catch { check("助手纯问答", false, "\(error)") }



// MARK: 12. 学期周次与跳过日期

do {
    let sem = AppFormat.isoDate.date(from: "2026-09-07")! // 第 1 周周一
    ScheduleItem.setSemesterStart(sem)
    check("周次: 第1周", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-08")!, semesterStart: sem) == 1)
    check("周次: 第9周(11/2)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-02")!, semesterStart: sem) == 9)
    check("周次: 第12周(11/23)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-23")!, semesterStart: sem) == 12)
    check("周次: 第13周(11/30)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-30")!, semesterStart: sem) == 13)
    check("周次: 早于学期为 nil", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-01")!, semesterStart: sem) == nil)

    // 周次范围过滤:第 9-12 周周一 8:00 的课
    let course = ScheduleItem()
    course.title = "第9-12周的课"
    course.isRecurring = true
    course.weekday = 1
    course.startMinute = 480
    course.endMinute = 580
    course.weekRangeEnabled = true
    course.weekStart = 9
    course.weekEnd = 12

    let inRange = AppFormat.isoDate.date(from: "2026-11-02")!   // 第9周周一
    let outOfRange = AppFormat.isoDate.date(from: "2026-11-30")! // 第13周周一
    check("周次: 范围内出现", course.instance(on: inRange) != nil)
    check("周次: 范围外不出现", course.instance(on: outOfRange) == nil)

    // 单次跳过
    course.skipDates = [inRange.startOfDay]
    check("周次: 跳过日期生效", course.instance(on: inRange) == nil)
    course.skipDates = []

    // 未设学期起点:宽容显示
    UserDefaults.standard.removeObject(forKey: "schedule.semesterStart")
    check("周次: 无学期起点时宽容显示", course.instance(on: inRange) != nil)
    ScheduleItem.setSemesterStart(sem)
} catch {
    check("学期周次", false, "\(error)")
}

// MARK: 结果

// MARK: 结果


// MARK: 12. 学期周次与跳过日期

do {
    let sem = AppFormat.isoDate.date(from: "2026-09-07")! // 第 1 周周一
    ScheduleItem.setSemesterStart(sem)
    check("周次: 第1周", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-08")!, semesterStart: sem) == 1)
    check("周次: 第9周(11/2)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-02")!, semesterStart: sem) == 9)
    check("周次: 第12周(11/23)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-23")!, semesterStart: sem) == 12)
    check("周次: 第13周(11/30)", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-11-30")!, semesterStart: sem) == 13)
    check("周次: 早于学期为 nil", ScheduleItem.weekNumberOf(AppFormat.isoDate.date(from: "2026-09-01")!, semesterStart: sem) == nil)

    // 周次范围过滤:第 9-12 周周一 8:00 的课
    let course = ScheduleItem()
    course.title = "第9-12周的课"
    course.isRecurring = true
    course.weekday = 1
    course.startMinute = 480
    course.endMinute = 580
    course.weekRangeEnabled = true
    course.weekStart = 9
    course.weekEnd = 12

    let inRange = AppFormat.isoDate.date(from: "2026-11-02")!   // 第9周周一
    let outOfRange = AppFormat.isoDate.date(from: "2026-11-30")! // 第13周周一
    check("周次: 范围内出现", course.instance(on: inRange) != nil)
    check("周次: 范围外不出现", course.instance(on: outOfRange) == nil)

    // 单次跳过
    course.skipDates = [inRange.startOfDay]
    check("周次: 跳过日期生效", course.instance(on: inRange) == nil)
    course.skipDates = []

    // 未设学期起点:宽容显示
    UserDefaults.standard.removeObject(forKey: "schedule.semesterStart")
    check("周次: 无学期起点时宽容显示", course.instance(on: inRange) != nil)
    ScheduleItem.setSemesterStart(sem)
} catch {
    check("学期周次", false, "\(error)")
}

// MARK: 结果

// MARK: 结果

// MARK: 计划本与日程同源、重复及独立完成记录
let planMonday = AppFormat.isoDate.date(from: "2026-11-02")!
let planTuesday = planMonday.addingDays(1)
let dayPlan = ScheduleItem()
dayPlan.title = "每日阅读"; dayPlan.isPlan = true; dayPlan.planAnchorDate = planMonday
check("计划: 单次只在指定日出现", PlannerEngine.occurs(dayPlan, on: planMonday) && !PlannerEngine.occurs(dayPlan, on: planTuesday))
check("计划: 未定时间不伪造日程", dayPlan.instance(on: planMonday) == nil)
dayPlan.planHasTime = true; dayPlan.startMinute = 900; dayPlan.endMinute = 960
check("计划: 定时直接出现在同源日程", dayPlan.instance(on: planMonday)?.item.id == dayPlan.id && dayPlan.instance(on: planMonday)?.durationMinutes == 60)
dayPlan.planRepeatRaw = PlanRepeat.daily.rawValue
check("计划: 每天重复", PlannerEngine.occurs(dayPlan, on: planTuesday) && dayPlan.instance(on: planMonday.addingDays(6)) != nil)
check("计划: 开始日前不出现", !PlannerEngine.occurs(dayPlan, on: planMonday.addingDays(-1)))
dayPlan.planEndDate = planTuesday
check("计划: 截止日包含当天", PlannerEngine.occurs(dayPlan, on: planTuesday) && !PlannerEngine.occurs(dayPlan, on: planTuesday.addingDays(1)))
dayPlan.planEndDate = nil; dayPlan.planRepeatRaw = PlanRepeat.weekly.rawValue; dayPlan.planWeekdays = [1, 3, 5]
check("计划: 每周多日重复", PlannerEngine.occurs(dayPlan, on: planMonday) && !PlannerEngine.occurs(dayPlan, on: planTuesday) && PlannerEngine.occurs(dayPlan, on: planMonday.addingDays(2)))
let mondayDone = PlanCompletion(itemID: dayPlan.id, periodDate: planMonday)
check("计划: 当天完成只影响当天", PlannerEngine.completed(dayPlan, on: planMonday, records: [mondayDone]) && !PlannerEngine.completed(dayPlan, on: planMonday.addingDays(2), records: [mondayDone]))
let weekPlan = ScheduleItem(); weekPlan.isPlan = true; weekPlan.planScopeRaw = 1; weekPlan.planAnchorDate = planTuesday
check("计划: 周任务归入周一到周日", PlannerEngine.occurs(weekPlan, on: planMonday) && PlannerEngine.occurs(weekPlan, on: planMonday.addingDays(6)) && !PlannerEngine.occurs(weekPlan, on: planMonday.addingDays(7)))
weekPlan.planRepeatRaw = PlanRepeat.weekly.rawValue
check("计划: 每周重复跨月", PlannerEngine.occurs(weekPlan, on: planMonday.addingDays(35)))
let weekDone = PlanCompletion(itemID: weekPlan.id, periodDate: planMonday, scopeRaw: 1)
check("计划: 一周内完成状态一致", PlannerEngine.completed(weekPlan, on: planMonday.addingDays(6), records: [weekDone]))
check("计划: 下周完成状态独立", !PlannerEngine.completed(weekPlan, on: planMonday.addingDays(7), records: [weekDone]))
weekPlan.planScopeRaw = 0
check("计划: 周工作改为当天任务不继承错误完成", !PlannerEngine.completed(weekPlan, on: planMonday, records: [weekDone]))
dayPlan.skipDates = [planMonday]
check("计划: 跳过日期不显示", !PlannerEngine.occurs(dayPlan, on: planMonday) && dayPlan.instance(on: planMonday) == nil)
dayPlan.skipDates = []; dayPlan.endMinute = 890
check("计划: 非法时间不生成反向日程", dayPlan.instance(on: planMonday) == nil)
let ordinary = ScheduleItem.makeOneOff(title: "原来的活动", start: planMonday.addingTimeInterval(8 * 3600), durationMinutes: 60)
check("计划: 原有日程默认保持原样", !ordinary.isPlan && ordinary.instance(on: planMonday) != nil)
var dstCal = Calendar(identifier: .gregorian); dstCal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
let dstBase = dstCal.date(from: DateComponents(year: 2026, month: 3, day: 7))!
let dstPlan = ScheduleItem(); dstPlan.isPlan = true; dstPlan.planAnchorDate = dstBase; dstPlan.planRepeatRaw = 1
let dstTomorrow = dstCal.date(byAdding: .day, value: 1, to: dstBase)!
check("计划: 夏令时按自然日重复", PlannerEngine.occurs(dstPlan, on: dstTomorrow, calendar: dstCal))
let dstDone = PlanCompletion(itemID: dstPlan.id, periodDate: dstCal.startOfDay(for: dstBase))
check("计划: 夏令时不串完成日期", !PlannerEngine.completed(dstPlan, on: dstTomorrow, records: [dstDone], calendar: dstCal))


// MARK: 助手当前输入、跨领域拦截与日程补丁
let actionDay = AppFormat.isoDate.date(from: "2026-11-03")!
let actionEvent = ScheduleItem.makeOneOff(title: "组会", start: actionDay.addingTimeInterval(15 * 3600), durationMinutes: 60, location: "实验室")
let actionMed = Medication(); actionMed.name = "维生素C"; actionMed.timesMinutes = [480]
let appContext = AssistantContextInput(todayLine: "2026-11-03 周二", scheduleLines: ["组会"], medicationLines: ["维生素C"], intakeKcal: 1800)
let originalInput = "把组会改到17点，不要记录用药"
let outgoing = AssistantService.instructionMessages(context: appContext, userText: originalInput, imageJPEG: nil, history: [AssistantHistoryTurn(role: "user", text: "维生素C吃过了")])
check("助手: 本轮原话是最后的用户消息", outgoing.last?["role"] as? String == "user" && outgoing.last?["content"] as? String == originalInput)
check("助手: prompt 包含当前输入而非仅背景", AssistantService.buildPrompt(context: appContext, userText: originalInput, hasImage: false).contains(originalInput))
var wrongMedicine = AssistantOperation(type: "take_medication", title: "维生素C", time: "08:00")
func rejectsAction(_ op: AssistantOperation, text: String, logs: [MedicationLog] = []) -> Bool {
    do { _ = try AssistantActionPolicy.prepare(op, userText: text, schedules: [actionEvent], medications: [actionMed], logs: logs, now: actionDay.addingTimeInterval(12 * 3600)); return false } catch { return true }
}
check("助手: 改日程绝不执行背景用药操作", rejectsAction(wrongMedicine, text: originalInput))
check("助手: 询问是否吃过不能写已服", rejectsAction(wrongMedicine, text: "我今天吃了维生素C吗？"))
check("助手: 否定服药不能写已服", rejectsAction(wrongMedicine, text: "我没吃维生素C"))
check("助手: 提醒服药不能当已服", rejectsAction(wrongMedicine, text: "提醒我维生素C吃了以后再喝水"))
check("助手: 禁止记账不会被当肯定句", rejectsAction(wrongMedicine, text: "不要说维生素C吃了，也不要记账"))
check("助手: 明确服药才可生成待核对方案", !rejectsAction(wrongMedicine, text: "维生素 C 已服用"))
wrongMedicine.time = "09:00"
check("助手: 不能编造计划外服药时点", rejectsAction(wrongMedicine, text: "维生素C已服用"))
wrongMedicine.time = "08:00"
let existingDose = MedicationLog(medicationID: actionMed.id, medicationName: actionMed.name, scheduledAt: actionDay.addingTimeInterval(8 * 3600), taken: false, actedAt: actionDay)
check("助手: 已有用药记录不覆盖", rejectsAction(wrongMedicine, text: "维生素C已服用", logs: [existingDose]))
var updateOp = AssistantOperation(type: "update_schedule", start: "17:00")
updateOp.targetID = actionEvent.id.uuidString; updateOp.originalDate = "2026-11-03"
let readyEdit = try AssistantActionPolicy.prepare(updateOp, userText: "把组会改到17点", schedules: [actionEvent], medications: [actionMed], logs: [], now: actionDay)
check("助手: 仅改开始保留原时长", readyEdit.start == actionDay.addingTimeInterval(17 * 3600) && readyEdit.end == actionDay.addingTimeInterval(18 * 3600))
check("助手: 未要求修改的地点名称保留", readyEdit.title == "组会" && readyEdit.location == "实验室")
check("助手: 方案生成不修改原对象", actionEvent.eventStart == actionDay.addingTimeInterval(15 * 3600))
updateOp.targetID = UUID().uuidString
check("助手: 不存在的目标不猜测", rejectsAction(updateOp, text: "把组会改到17点"))
updateOp.targetID = actionEvent.id.uuidString; updateOp.end = "16:00"
check("助手: 反向时间不执行", rejectsAction(updateOp, text: "把组会改到17点"))
let falseAdd = AssistantOperation(type: "add_schedule", title: "组会", date: "2026-11-03", start: "17:00", end: "18:00")
check("助手: 修改不能偷换为新增", rejectsAction(falseAdd, text: "把组会改到17点"))
check("助手: 非法日期严格拒绝", AssistantActionPolicy.date("2026-02-30") == nil && AssistantActionPolicy.date("2026-11-03") != nil)

// MARK: 热量历史的数据完整性与历史参考
let energyNow = actionDay.addingTimeInterval(20 * 3600), energyYesterday = actionDay.addingDays(-1)
let energyMeal = MealRecord(); energyMeal.date = energyYesterday.addingTimeInterval(12 * 3600); energyMeal.items = [FoodItem(name: "已记录", kcal: 1800)]
let energyReference = EnergyReference(source: 0, formulaBMR: 1600, measuredBMR: nil, measuredAt: nil, activityFactor: 1.2)
let energyHistory = EnergyHistoryEngine.days(ending: actionDay, count: 2, meals: [energyMeal], basal: [energyYesterday: 1600], active: [energyYesterday: 400], references: [], current: energyReference, now: energyNow)
check("历史热量: 缺口按消耗减摄入", energyHistory.first?.gap == 200)
check("历史热量: 无饮食记录不伪造巨大缺口", energyHistory.last?.gap == nil && energyHistory.last?.recordedMeals == 0)
check("历史热量: 完整健康能量不冒充回算", energyHistory.first?.reconstructed == false)
let zeroMeal = MealRecord(); zeroMeal.date = actionDay; zeroMeal.items = [FoodItem(name: "明确0摄入", kcal: 0)]
let zeroHistory = EnergyHistoryEngine.days(ending: actionDay, count: 1, meals: [zeroMeal], basal: [actionDay: 1600], active: [actionDay: 0], references: [], current: energyReference, now: energyNow)[0]
check("历史热量: 活动0与缺失区分", zeroHistory.active == 0 && !zeroHistory.estimated)
check("历史热量: 明确记录0摄入可以计算", zeroHistory.gap == 1600)
let draftMeal = MealRecord(); draftMeal.date = actionDay; draftMeal.imageFileName = "draft.jpg"
let draftHistory = EnergyHistoryEngine.days(ending: actionDay, count: 1, meals: [draftMeal], basal: [:], active: [:], references: [], current: energyReference, now: energyNow)[0]
check("历史热量: 仅照片草稿不当已记录摄入", draftHistory.gap == nil && draftHistory.draftMeals == 1)
let fallbackHistory = EnergyHistoryEngine.days(ending: actionDay, count: 1, meals: [zeroMeal], basal: [:], active: [:], references: [], current: energyReference, now: actionDay.addingDays(2))[0]
check("历史热量: 缺失能量估算并标记", abs((fallbackHistory.totalBurn ?? 0) - 1920) < 0.001 && fallbackHistory.estimated && fallbackHistory.reconstructed)
let oldEnergy = EnergySettingsRecord(); oldEnergy.effectiveAt = energyYesterday.addingDays(-2); oldEnergy.bmrSource = 2; oldEnergy.formulaBMR = 1600; oldEnergy.measuredBMR = 1500; oldEnergy.activityFactor = 1.2
let newEnergy = EnergySettingsRecord(); newEnergy.effectiveAt = actionDay; newEnergy.bmrSource = 2; newEnergy.formulaBMR = 1700; newEnergy.measuredBMR = 2000; newEnergy.activityFactor = 1.2
let snapshotHistory = EnergyHistoryEngine.days(ending: actionDay, count: 2, meals: [energyMeal, zeroMeal], basal: [:], active: [energyYesterday: 400, actionDay: 400], references: [oldEnergy, newEnergy], current: energyReference, now: actionDay.addingDays(2))
check("历史热量: 新BMR不回写旧日期", snapshotHistory[0].basal == 1500 && snapshotHistory[1].basal == 2000)
// 当天行折算、完整天不折算(固定时钟 6:00 → 当天估算应为全天的 25%)
let txFixedNow = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 6))!
let txTodayRow = Calendar.current.startOfDay(for: txFixedNow)
let txPastRow = txTodayRow.addingDays(-1)
let txHistory = EnergyHistoryEngine.days(ending: txTodayRow, count: 2, meals: [], basal: [:], active: [:], references: [], current: energyReference, now: txFixedNow)
check("历史热量: 当天估算折算完整天不折算", txHistory[0].basal == 1600 && txHistory[0].date == txPastRow && (txHistory[1].basal ?? 1600) < 1600 && txHistory[1].estimated, "6:00 当天行不得显示全天预估")
check("历史热量: 医院参考单列来源", snapshotHistory[0].basalSource == "医院实测全天参考" && !snapshotHistory[0].reconstructed)
let futureHistory = EnergyHistoryEngine.days(ending: actionDay.addingDays(20), count: 2, meals: [], basal: [:], active: [:], references: [], current: energyReference, now: energyNow)
check("历史热量: 不生成未来日期", futureHistory.last?.date == actionDay)
let surplusMeal = MealRecord(); surplusMeal.date = actionDay; surplusMeal.items = [FoodItem(name: "已记录", kcal: 2300)]
let surplusDay = EnergyHistoryEngine.days(ending: actionDay, count: 1, meals: [surplusMeal], basal: [actionDay: 1600], active: [actionDay: 400], references: [], current: energyReference, now: energyNow)[0]
check("历史热量: 盈余方向正确", surplusDay.gap == -300 && surplusDay.status == "盈余")

check("助手: 引述模型错误回复不当成服药确认", rejectsAction(wrongMedicine, text: "你说我吃了维生素C"))
let anotherEvent = ScheduleItem.makeOneOff(title: "另一场会议", start: actionDay.addingTimeInterval(13 * 3600), durationMinutes: 60)
var mismatchedTarget = AssistantOperation(type: "update_schedule", start: "17:00"); mismatchedTarget.targetID = anotherEvent.id.uuidString
do {
    _ = try AssistantActionPolicy.prepare(mismatchedTarget, userText: "把组会改到17点", schedules: [actionEvent, anotherEvent], medications: [], logs: [], now: actionDay)
    check("助手: 不接受与明确日程名不符的目标", false)
} catch { check("助手: 不接受与明确日程名不符的目标", true) }


// MARK: 热量历史按自然日/周/月
let periodCal = Calendar(identifier: .gregorian)
let periodDate = AppFormat.isoDate.date(from: "2026-11-03")!
let naturalWeek = EnergyHistoryPeriod.week.interval(containing: periodDate, calendar: periodCal)
check("热量周期: 周一开始周日结束", AppFormat.isoDate.string(from: naturalWeek.start) == "2026-11-02" && AppFormat.isoDate.string(from: naturalWeek.end) == "2026-11-09")
let dayRange = EnergyHistoryPeriod.day.elapsedRange(containing: periodDate, now: periodDate.addingTimeInterval(72000), calendar: periodCal)
check("热量周期: 按日只有一日", dayRange.count == 1 && dayRange.start == periodDate && dayRange.last == periodDate)
let partialWeek = EnergyHistoryPeriod.week.elapsedRange(containing: periodDate, now: periodDate.addingTimeInterval(72000), calendar: periodCal)
check("热量周期: 本周不生成未来日期", partialWeek.count == 2 && partialWeek.last == periodDate)
let pastWeek = EnergyHistoryPeriod.week.elapsedRange(containing: periodDate.addingDays(-7), now: periodDate, calendar: periodCal)
check("热量周期: 过去整周七日", pastWeek.count == 7)
let february = AppFormat.isoDate.date(from: "2024-02-15")!
let leapMonth = EnergyHistoryPeriod.month.elapsedRange(containing: february, now: periodDate, calendar: periodCal)
check("热量周期: 闰年二月29日", leapMonth.count == 29 && AppFormat.isoDate.string(from: leapMonth.last) == "2024-02-29")
let monthStart = EnergyHistoryPeriod.month.interval(containing: periodDate, calendar: periodCal)
check("热量周期: 自然月起止", AppFormat.isoDate.string(from: monthStart.start) == "2026-11-01" && AppFormat.isoDate.string(from: monthStart.end) == "2026-12-01")
let jan31 = AppFormat.isoDate.date(from: "2026-01-31")!
check("热量周期: 月末翻页不跳月", AppFormat.isoDate.string(from: EnergyHistoryPeriod.month.moved(from: jan31, by: 1, calendar: periodCal)) == "2026-02-01")
let january = AppFormat.isoDate.date(from: "2026-01-15")!
check("热量周期: 翻月支持跨年", AppFormat.isoDate.string(from: EnergyHistoryPeriod.month.moved(from: january, by: -1, calendar: periodCal)) == "2025-12-01")
var energyDST = Calendar(identifier: .gregorian); energyDST.timeZone = TimeZone(identifier: "America/Los_Angeles")!
let dstMonthDate = energyDST.date(from: DateComponents(year: 2026, month: 3, day: 15))!
let dstMonthEnd = energyDST.date(from: DateComponents(year: 2026, month: 4, day: 2))!
check("热量周期: 夏令时月份仍为31自然日", EnergyHistoryPeriod.month.elapsedRange(containing: dstMonthDate, now: dstMonthEnd, calendar: energyDST).count == 31)
let matchingTotals = EnergyHistoryTotals(days: [energyHistory[0], zeroHistory, draftHistory])
check("热量周期: 缺记录日期不计入总消耗", matchingTotals.included.count == 2 && matchingTotals.burn == 3600 && matchingTotals.intake == 1800 && matchingTotals.gap == 1800)
check("热量周期: 无记录不显示周期缺口", EnergyHistoryTotals(days: [draftHistory]).gap == nil)
let offsetTotals = EnergyHistoryTotals(days: [energyHistory[0], surplusDay])
check("热量周期: 缺口盈余按净值汇总", offsetTotals.gap == -100 && offsetTotals.status == "合计盈余")

print("\n======== 冒烟测试结果: \(passed) 通过 / \(failed) 失败 ========")
exit(failed == 0 ? 0 : 1)
