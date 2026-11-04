import XCTest
import CoreLocation

/// 全模块 UI 回归:在隔离模拟器中实际操作 App,
/// 覆盖 日程/饮食/用药 的创建、编辑、删除、跨启动持久化,
/// 设置入口、邮件错误路径、HealthKit 授权弹窗与真实数据流。
/// 说明:种子数据/自检/mock 端点均为 DEBUG 构建专用,Release 正式包不可触发。
final class LifeManagerUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(seed: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        var args = extra
        if seed { args.append("-uitest-seed") }
        app.launchArguments = args
        app.launch()
        return app
    }

    private func tapTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.tabBars.buttons[name]
        XCTAssertTrue(tab.waitForExistence(timeout: 8), "底部 Tab「\(name)」不存在")
        tab.tap()
    }

    private func button(_ app: XCUIApplication, _ label: String, timeout: TimeInterval = 8) -> XCUIElement {
        let b = app.buttons[label]
        XCTAssertTrue(b.waitForExistence(timeout: timeout), "按钮「\(label)」不存在")
        return b
    }

    /// 点按开关并校验状态,未打开则重试(坐标点按偶发不生效)
    private func ensureSwitchOn(_ sw: XCUIElement, in app: XCUIApplication) {
        reveal(sw, in: app)
        var tries = 0
        while (sw.value as? String) != "1" && tries < 4 {
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            _ = sw.waitForExistence(timeout: 1)
            tries += 1
        }
        XCTAssertTrue((sw.value as? String) == "1", "开关未能打开")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<16 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "未找到可点击的元素：\(element)")
    }

    private func dayID(_ date: Date) -> String {
        let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd"
        return "scheduleDay-" + format.string(from: date)
    }

    func testPlannerDailyCompletionAndCalendarSync() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "1"])
        let name = "每日计划回归\(Int(Date().timeIntervalSince1970))"
        button(app, "添加日程").tap(); button(app, "添加计划").tap()
        replaceText(app.textFields["planTitleInput"], with: name)
        button(app, "收起键盘").tap()
        ensureSwitchOn(app.switches["planHasTimeToggle"], in: app)
        let repeatPicker = app.descendants(matching: .any)["planRepeatPicker"].firstMatch
        reveal(repeatPicker, in: app); repeatPicker.tap()
        button(app, "每天").tap()
        // 选完重复后等编辑页返回(压栈选择页弹回有转场),再保存
        XCTAssertTrue(app.navigationBars["添加计划"].waitForExistence(timeout: 6), "重复选择后未返回编辑页")
        button(app, "保存").tap()
        // 等编辑页关闭(保存生效);偶发首击未触发时重按一次
        let editorTitle = app.navigationBars["编辑计划"]
        if editorTitle.waitForExistence(timeout: 3) {
            button(app, "保存").tap()
        }
        let complete = app.buttons["完成：" + name]
        reveal(complete, in: app); complete.tap()
        XCTAssertTrue(app.buttons["撤销完成：" + name].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["日视图"].tap()
        let sameTask = app.staticTexts[name]
        reveal(sameTask, in: app)
        XCTAssertTrue(app.buttons["撤销完成：" + name].exists, "日程与计划本共享完成状态")
        let today = Date()
        // 上方周条始终可点；周日时下一周后再选周一。
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        if Calendar.current.component(.weekday, from: today) == 1 { button(app, "下一周").tap() }
        button(app, dayID(tomorrow)).tap()
        reveal(app.buttons["完成：" + name], in: app)
        XCTAssertTrue(app.buttons["完成：" + name].exists, "明天的重复计划不能继承今天完成")
        app.terminate(); app.launch()
        reveal(app.buttons["撤销完成：" + name], in: app)
        reveal(app.staticTexts[name], in: app); app.staticTexts[name].tap()
        XCTAssertTrue(app.navigationBars["编辑计划"].waitForExistence(timeout: 5))
        let edited = name + "修改"
        replaceText(app.textFields["planTitleInput"], with: edited); button(app, "收起键盘").tap(); button(app, "保存").tap()
        reveal(app.staticTexts[edited], in: app)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "计划与日程同步"; shot.lifetime = .keepAlways; add(shot)
        app.staticTexts[edited].tap(); let remove = app.buttons["删除此计划"]; reveal(remove, in: app); remove.tap()
        XCTAssertFalse(app.staticTexts[edited].waitForExistence(timeout: 3))
    }

    func testWeeklyPlannerCompletionAndUnscheduledTask() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "1"])
        let name = "每周工作回归\(Int(Date().timeIntervalSince1970))"
        button(app, "添加日程").tap(); button(app, "添加本周工作").tap()
        replaceText(app.textFields["planTitleInput"], with: name); button(app, "收起键盘").tap()
        let picker = app.descendants(matching: .any)["planRepeatPicker"].firstMatch
        reveal(picker, in: app); picker.tap(); button(app, "每周").tap()
        button(app, "保存").tap()
        // 等编辑页关闭(保存生效);偶发首击未触发时重按一次
        let editorTitle = app.navigationBars["编辑计划"]
        if editorTitle.waitForExistence(timeout: 3) {
            button(app, "保存").tap()
        }
        let complete = app.buttons["完成：" + name]
        reveal(complete, in: app); complete.tap()
        button(app, "下一周").tap()
        reveal(app.buttons["完成：" + name], in: app)
        XCTAssertTrue(app.buttons["完成：" + name].exists)
        button(app, "上一周").tap()
        reveal(app.buttons["撤销完成：" + name], in: app)
        app.staticTexts[name].tap()
        let scope = app.descendants(matching: .any)["planScopePicker"].firstMatch
        scope.tap(); button(app, "当天计划").tap()
        button(app, "保存").tap()
        reveal(app.buttons["完成：" + name], in: app)
        XCTAssertTrue(app.buttons["完成：" + name].exists, "周目标改为当天任务后不误用周完成记录")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "计划本当天与本周工作"; shot.lifetime = .keepAlways; add(shot)
        app.staticTexts[name].tap(); let remove = app.buttons["删除此计划"]; reveal(remove, in: app); remove.tap()
    }

    func testAssistantScheduleEditCannotRecordMedication() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0", "-uitest-assistant-guard-fixture", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])
        button(app, "openAssistantButton").tap(); app.segmentedControls.buttons["执行指令"].tap()
        replaceText(app.textFields["assistantMessageInput"], with: "把日程改到17点，故意串台回归")
        button(app, "发送消息").tap()
        let rejected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已拦截用药操作'")).firstMatch
        XCTAssertTrue(rejected.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["确认记录服药"].exists)
        XCTAssertFalse(app.staticTexts["已记录你吃了维生素C"].exists, "不能把模型的虚假完成声明展示为结果")
        replaceText(app.textFields["assistantMessageInput"], with: "把助手调课回归改到今天17点")
        button(app, "发送消息").tap()
        let confirm = app.buttons["确认修改日程"]
        reveal(confirm, in: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        let preview = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '修改日程：助手调课回归' AND label CONTAINS '15:00–16:00' AND label CONTAINS '17:00–18:00'")).firstMatch
        XCTAssertTrue(preview.exists)
        XCTAssertFalse(app.staticTexts["已记录你吃了维生素C"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "助手核对日程修改方案"; shot.lifetime = .keepAlways; add(shot)
        confirm.tap()
        let receipt = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '执行成功：'")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 8))
        button(app, "完成").tap(); tapTab(app, "日程")
        reveal(app.staticTexts["助手调课回归"], in: app)
        XCTAssertTrue(app.staticTexts["17:00"].exists)
        tapTab(app, "今日"); button(app, "设置入口").tap()
        let manage = app.buttons["药物与提醒"]; reveal(manage, in: app); manage.tap()
        button(app, "服药历史").tap()
        XCTAssertFalse(app.staticTexts["维生素C"].exists, "改日程不能写入服药历史")
    }

    func testEnergyGapHistoryAndDailyDetails() throws {
        let app = launch(seed: true, extra: ["-uitest-in-memory", "-uitest-energy-fixture"])
        let link = app.buttons["energyHistoryLink"]
        reveal(link, in: app); link.tap()
        XCTAssertTrue(app.navigationBars["热量缺口历史"].waitForExistence(timeout: 8))
        app.segmentedControls.buttons["日"].tap(); button(app, "energyHistoryEarlier").tap()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        let row = app.descendants(matching: .any)["energyHistoryDay-" + fmt.string(from: yesterday)].firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("缺口 200 千卡"), row.label)
        row.tap()
        XCTAssertTrue(app.navigationBars["每日能量明细"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1600 + 400 − 1800 = 200'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["健康静息能量"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "按日查看热量缺口明细"; shot.lifetime = .keepAlways; add(shot)
        app.navigationBars.buttons.firstMatch.tap()
        for _ in 0..<4 { if app.buttons["energyHistoryEarlier"].isHittable { break }; app.swipeDown() }
        button(app, "energyHistoryEarlier").tap()
        XCTAssertTrue(app.descendants(matching: .any)["energyPeriodBalance"].firstMatch.label.contains("合计盈余"))
        button(app, "energyHistoryEarlier").tap()
        let emptyDate = Calendar.current.date(byAdding: .day, value: -3, to: Date())!
        let emptyDay = app.descendants(matching: .any)["energyHistoryDay-" + fmt.string(from: emptyDate)].firstMatch
        reveal(emptyDay, in: app)
        XCTAssertTrue(emptyDay.label.contains("未记录摄入"), emptyDay.label)
    }

    func testEnergyDayWeekMonthNavigation() throws {
        let app = launch(seed: true, extra: ["-uitest-in-memory", "-uitest-energy-fixture"])
        let link = app.buttons["energyHistoryLink"]; reveal(link, in: app); link.tap()
        XCTAssertTrue(app.navigationBars["热量缺口历史"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.segmentedControls.buttons["周"].isSelected)
        XCTAssertFalse(app.buttons["energyHistoryLater"].isEnabled)
        button(app, "energyHistoryEarlier").tap()
        XCTAssertTrue(app.buttons["energyHistoryLater"].isEnabled)
        button(app, "energyHistoryCurrent").tap()
        app.segmentedControls.buttons["月"].tap()
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy年M月"
        XCTAssertEqual(app.staticTexts["energyHistoryPeriodTitle"].label, f.string(from: Date()))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "热量历史按自然月汇总"; shot.lifetime = .keepAlways; add(shot)
        button(app, "energyHistoryEarlier").tap()
        let cal = Calendar.current
        let currentMonth = cal.dateInterval(of: .month, for: Date())!.start
        let previousMonth = cal.date(byAdding: .month, value: -1, to: currentMonth)!
        XCTAssertEqual(app.staticTexts["energyHistoryPeriodTitle"].label, f.string(from: previousMonth))
        button(app, "energyHistoryCurrent").tap()
        app.segmentedControls.buttons["日"].tap()
        f.dateFormat = "yyyy.MM.dd"
        XCTAssertEqual(app.staticTexts["energyHistoryPeriodTitle"].label, f.string(from: Date()))
        XCTAssertFalse(app.buttons["energyHistoryLater"].isEnabled)
    }

    func testVisibleAIConversationRemembersHistory() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0", "-uitest-chat-fixture", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])
        let homeShot = XCTAttachment(screenshot: app.screenshot()); homeShot.name = "首页AI对话入口"; homeShot.lifetime = .keepAlways; add(homeShot)
        button(app, "openAssistantButton").tap()
        XCTAssertTrue(app.navigationBars["AI 对话"].waitForExistence(timeout: 5))
        if app.buttons["清空记录"].isEnabled {
            button(app, "清空记录").tap(); app.alerts.buttons["清空"].tap()
        }
        replaceText(app.textFields["assistantMessageInput"], with: "请记住我的代号是橙子")
        button(app, "发送消息").tap()
        XCTAssertTrue(app.staticTexts["好的，我记住了，你的代号是橙子。"].waitForExistence(timeout: 15))
        app.terminate(); app.launch(); button(app, "openAssistantButton").tap()
        XCTAssertTrue(app.staticTexts["好的，我记住了，你的代号是橙子。"].waitForExistence(timeout: 8))
        replaceText(app.textFields["assistantMessageInput"], with: "我的代号是什么")
        button(app, "发送消息").tap()
        XCTAssertTrue(app.staticTexts["你的代号是橙子，来自上一轮对话。"].waitForExistence(timeout: 15))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "AI对话连续追问与本机历史"; shot.lifetime = .keepAlways; add(shot)
        app.segmentedControls.buttons["执行指令"].tap()
        replaceText(app.textFields["assistantMessageInput"], with: "今天有哪些安排")
        button(app, "发送消息").tap()
        XCTAssertTrue(app.staticTexts["今天的安排可以在日程与计划本查看。"].waitForExistence(timeout: 15))
        button(app, "清空记录").tap(); app.alerts.buttons["清空"].tap(); button(app, "完成").tap()
    }

    func testExerciseOnlyInterface() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "3"])
        allowHealthIfPresented(app)
        XCTAssertTrue(app.navigationBars["运动"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["身体数据"].exists)
        XCTAssertFalse(app.staticTexts["睡眠"].exists)
        XCTAssertFalse(app.staticTexts["心率"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["workoutHistoryLink"].firstMatch.exists)
    }

    func testMyDaysDashboardAndWorkoutHistory() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0"])
        let history = app.descendants(matching: .any)["workoutHistoryLink"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let top = XCTAttachment(screenshot: app.screenshot())
        top.name = "MyDays-首页顶部"
        top.lifetime = .keepAlways
        add(top)
        reveal(history, in: app)
        history.tap()
        XCTAssertTrue(app.navigationBars["锻炼记录"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["每次锻炼"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.swipeDown()
        let explanation = app.buttons["热量差怎么算？"]
        reveal(explanation, in: app)
        explanation.tap()
        XCTAssertTrue(app.staticTexts["缺口 = 总消耗 − 已摄入；摄入超过消耗时显示盈余。"].waitForExistence(timeout: 5))
        let activity = app.staticTexts["今日活动"]
        reveal(activity, in: app)
        app.swipeUp()
        let rings = XCTAttachment(screenshot: app.screenshot())
        rings.name = "MyDays-首页活动圆环"
        rings.lifetime = .keepAlways
        add(rings)
    }

    func testCustomMedicationCyclePersists() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0"])
        let manage = app.buttons["管理"]
        reveal(manage, in: app)
        manage.tap()
        button(app, "添加药物").tap()
        let field = app.textFields["药名(如 阿莫西林)"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let name = "周期测试\(Int(Date().timeIntervalSince1970))"
        field.tap()
        field.typeText(name)
        let cycle = app.descendants(matching: .any)["medicationCyclePicker"].firstMatch
        reveal(cycle, in: app)
        cycle.tap()
        button(app, "每隔 N 天").tap()
        let addTime = app.buttons["确认添加该时间"]
        reveal(addTime, in: app)
        addTime.tap()
        button(app, "保存").tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["每隔 2 天"].exists)
        app.terminate()
        app.launch()
        let manageAgain = app.buttons["管理"]
        reveal(manageAgain, in: app)
        manageAgain.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
        app.staticTexts[name].tap()
        let cycleAgain = app.descendants(matching: .any)["medicationCyclePicker"].firstMatch
        reveal(cycleAgain, in: app)
        XCTAssertTrue(cycleAgain.label.contains("每隔 N 天") || app.staticTexts["每隔 2 天服药"].exists)
        let delete = app.buttons["删除此药物"]
        reveal(delete, in: app)
        delete.tap()
        XCTAssertFalse(app.staticTexts[name].waitForExistence(timeout: 3))
    }

    func testAIProviderSettingsAndMockConnection() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])
        button(app, "设置入口").tap()
        let picker = app.descendants(matching: .any)["aiProviderPicker"].firstMatch
        reveal(picker, in: app)
        picker.tap()
        button(app, "DeepSeek").tap()
        let key = app.secureTextFields["API Key"]
        reveal(key, in: app)
        key.tap()
        key.typeText("sk-mydays-ui-test")
        let test = app.buttons["测试连接"]
        reveal(test, in: app)
        test.tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '✓ 文本模型连接成功'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 45), "文本模型连接结果未出现(首启迁移可能偏慢)")
        let original = app.textFields["文本模型（日程、邮件、文字饮食）"]
        XCTAssertEqual(original.value as? String, "deepseek-flash")
    }

    private func allowHealthIfPresented(_ app: XCUIApplication) {
        // iOS 26 的“全部打开”是 Cell，不能按 Button 查询。
        let all = app.cells["UIA.Health.AuthSheet.AllCategoryButton"]
        if all.waitForExistence(timeout: 8) { all.tap() }
        let allow = app.buttons["UIA.Health.Allow.Button"]
        if allow.waitForExistence(timeout: 5) {
            XCTAssertTrue(allow.isEnabled, "未启用健康数据权限")
            allow.tap()
        }
    }

    func testWorkoutDetailFromHealthKit() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0", "-workout-selftest"])
        allowHealthIfPresented(app)
        let link = app.descendants(matching: .any)["workoutHistoryLink"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        reveal(link, in: app)
        link.tap()
        let run = app.staticTexts["跑步"].firstMatch
        // 种子写入和概览查询异步完成，必要时拉一下刷新。
        if !run.waitForExistence(timeout: 12) { app.swipeDown() }
        XCTAssertTrue(run.waitForExistence(timeout: 15))
        run.tap()
        XCTAssertTrue(app.navigationBars["锻炼详情"].waitForExistence(timeout: 8))
        let distance = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '5.00' AND label CONTAINS '公里'")).firstMatch
        reveal(distance, in: app)
        XCTAssertTrue(distance.exists)
        let pace = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '6′00″ / 公里'")).firstMatch
        XCTAssertTrue(pace.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "MyDays-HealthKit锻炼详情"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func replaceText(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // 右对齐输入框点击中间会把光标放到旧值开头；先定位到末尾再清空。
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if let value = field.value as? String, !value.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    func testCustomNutritionAndMeasuredBMR() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "0"])
        button(app, "设置入口").tap()
        let macros = app.buttons["每日营养成分目标"]
        reveal(macros, in: app)
        macros.tap()
        let toggle = app.switches["customMacrosToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "0" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = "营养目标设置"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        replaceText(app.textFields["proteinTargetInput"], with: "120.5")
        replaceText(app.textFields["carbsTargetInput"], with: "210")
        replaceText(app.textFields["fatTargetInput"], with: "65")
        XCTAssertTrue(app.buttons["保存"].isEnabled)
        button(app, "保存").tap()
        let basal = app.buttons["基础代谢设置"]
        reveal(basal, in: app)
        basal.tap()
        app.descendants(matching: .any)["bmrSourcePicker"].firstMatch.tap()
        button(app, "医院实测数值").tap()
        replaceText(app.textFields["measuredBMRInput"], with: "1550.5")
        button(app, "保存").tap()
        app.terminate()
        app.launch()
        let status = app.staticTexts["含实测全天参考"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        let goal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '/ 120.5 g'")).firstMatch
        for _ in 0..<6 { if goal.exists { break }; app.swipeUp(velocity: .slow) }
        XCTAssertTrue(goal.exists)
    }

    func testPhotoDeleteAndMealDeleteRemainResponsive() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "2", "-uitest-camera"])
        button(app, "添加饮食记录").tap()
        for _ in 0..<2 {
            button(app, "拍照").tap()
            button(app, "模拟拍照").tap()
            button(app, "删除照片", timeout: 10).tap()
            XCTAssertTrue(app.buttons["从相册选择"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["模拟器测试相机"].exists, "删除误触发重拍")
        }
        button(app, "拍照").tap()
        button(app, "模拟拍照").tap()
        let add = app.buttons["添加一项"]
        reveal(add, in: app)
        add.tap()
        let food = app.textFields["食物名"]
        reveal(food, in: app)
        let name = "照片删除回归\(Int(Date().timeIntervalSince1970))"
        food.tap(); food.typeText(name)
        button(app, "保存").tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
        app.staticTexts[name].tap()
        let delete = app.buttons["删除此记录"]
        reveal(delete, in: app)
        delete.tap()
        XCTAssertFalse(app.staticTexts[name].waitForExistence(timeout: 3))
        button(app, "添加饮食记录").tap()
        XCTAssertTrue(app.navigationBars["记录一餐"].waitForExistence(timeout: 5))
        button(app, "取消").tap()
    }

    func testPairedMealPhotosPriceAndCachePreservation() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "2", "-uitest-camera", "-uitest-ai-fixture", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])
        button(app, "添加饮食记录").tap()
        button(app, "拍照").tap(); button(app, "模拟拍照").tap()
        XCTAssertTrue(app.buttons["删除照片"].waitForExistence(timeout: 8))
        let place = app.textFields["mealPlaceInput"]
        reveal(place, in: app); replaceText(place, with: "测试第一食堂"); button(app, "收起键盘").tap()
        let price = app.textFields["mealPriceInput"]
        reveal(price, in: app); replaceText(price, with: "12.30"); button(app, "收起键盘").tap()
        button(app, "保存").tap() // 仅保存餐前照，不强制先调用 AI。
        let savedPlace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '测试第一食堂' AND label CONTAINS '12.30'")).firstMatch
        XCTAssertTrue(savedPlace.waitForExistence(timeout: 10))
        savedPlace.tap()
        let disclosure = app.buttons["餐后照片（可选）"]
        reveal(disclosure, in: app); disclosure.tap()
        button(app, "拍餐后照").tap(); button(app, "模拟拍照").tap()
        let estimate = app.buttons["AI 对比实际摄入"]
        reveal(estimate, in: app); estimate.tap()
        let food = app.textFields["食物名"]
        reveal(food, in: app)
        XCTAssertEqual(food.value as? String, "米饭（双照测试）")
        button(app, "保存").tap()
        XCTAssertTrue(app.staticTexts["餐前餐后对比"].waitForExistence(timeout: 8))
        tapTab(app, "今日"); button(app, "设置入口").tap()
        let storage = app.buttons["存储与缓存"]
        reveal(storage, in: app); storage.tap()
        button(app, "清理缓存").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已保存记录及照片已保留'")).firstMatch.waitForExistence(timeout: 8))
        let snapshot = XCTAttachment(screenshot: app.screenshot()); snapshot.name = "存储与缓存说明"; snapshot.lifetime = .keepAlways; add(snapshot)
        app.terminate(); app.launch()
        let saved = app.staticTexts["米饭（双照测试）"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8)); saved.tap()
        XCTAssertTrue(app.buttons["删除照片"].waitForExistence(timeout: 8))
        let afterDelete = app.buttons["删除餐后照片"]
        reveal(afterDelete, in: app)
        XCTAssertTrue(afterDelete.waitForExistence(timeout: 8), "清缓存后餐后附件仍应可读")
        let checkPrice = app.textFields["mealPriceInput"]
        reveal(checkPrice, in: app); XCTAssertEqual(checkPrice.value as? String, "12.30")
        let checkPlace = app.textFields["mealPlaceInput"]
        XCTAssertEqual(checkPlace.value as? String, "测试第一食堂")
        let remove = app.buttons["删除此记录"]
        reveal(remove, in: app); remove.tap()
        XCTAssertFalse(app.staticTexts["米饭（双照测试）"].waitForExistence(timeout: 3))
    }

    private func answerLocationAlert(allow: Bool) {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let labels = allow ? ["Allow While Using App", "使用 App 时允许", "使用App时允许", "使用 App 期间"] : ["Don’t Allow", "Don't Allow", "不允许"]
        for label in labels where alert.buttons[label].exists { alert.buttons[label].tap(); return }
        XCTFail("未识别定位授权按钮：\(alert.debugDescription)")
    }

    // 仅模拟器：重置权限并设置合成位置，验证真实系统授权流程。
    @MainActor func testLocationRecordsSyntheticPoint() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("定位测试仅在隔离模拟器运行")
        #endif
        XCUIApplication().resetAuthorizationStatus(for: .location)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 31.2304, longitude: 121.4737))
        defer { XCUIDevice.shared.location = nil }
        let app = launch(seed: true, extra: ["-uitest-tab", "2"])
        button(app, "添加饮食记录").tap()
        let locate = app.buttons["定位记食堂"]
        reveal(locate, in: app); locate.tap()
        answerLocationAlert(allow: true)
        let remove = app.buttons["移除定位"]
        XCTAssertTrue(remove.waitForExistence(timeout: 25), "单次定位应返回坐标")
        let place = app.textFields["mealPlaceInput"]
        XCTAssertFalse((place.value as? String ?? "").isEmpty)
        let snapshot = XCTAttachment(screenshot: app.screenshot()); snapshot.name = "单次定位与手填食堂"; snapshot.lifetime = .keepAlways; add(snapshot)
        remove.tap()
        XCTAssertFalse(app.buttons["移除定位"].exists)
        button(app, "取消").tap()
    }

    @MainActor func testLocationDeniedAllowsManualPlace() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("定位测试仅在隔离模拟器运行")
        #endif
        XCUIApplication().resetAuthorizationStatus(for: .location)
        let app = launch(seed: true, extra: ["-uitest-tab", "2"])
        button(app, "添加饮食记录").tap()
        let locate = app.buttons["定位记食堂"]
        reveal(locate, in: app); locate.tap()
        answerLocationAlert(allow: false)
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '未获定位权限'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        replaceText(app.textFields["mealPlaceInput"], with: "手填食堂")
        button(app, "收起键盘").tap(); button(app, "取消").tap()
    }

    func testScheduleAITextRefinement() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "1", "-uitest-ai-fixture", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])
        button(app, "添加日程").tap(); button(app, "AI 识别(截图/文字)").tap()
        XCTAssertTrue(app.buttons["选择日程／课表截图"].exists)
        let input = app.textFields["scheduleInitialInput"]
        replaceText(input, with: "明天下午3点到5点社团会议，地点活动中心"); button(app, "收起键盘").tap()
        button(app, "开始 AI 解析").tap()
        let followUp = app.textFields["scheduleFollowUpInput"]
        reveal(followUp, in: app)
        replaceText(followUp, with: "改成今天18点到19点，地点图书馆"); button(app, "收起键盘").tap()
        let adjust = app.buttons["按文字调整草稿"]
        reveal(adjust, in: app); adjust.tap()
        let revised = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '18:00-19:00' AND label CONTAINS '图书馆'")).firstMatch
        reveal(revised, in: app)
        XCTAssertTrue(revised.exists)
        let snapshot = XCTAttachment(screenshot: app.screenshot()); snapshot.name = "AI日程文字互动"; snapshot.lifetime = .keepAlways; add(snapshot)
        let importButton = app.buttons["导入所选日程"]
        reveal(importButton, in: app); importButton.tap()
        XCTAssertTrue(app.staticTexts["图书馆"].waitForExistence(timeout: 8))
        app.staticTexts["社团会议"].firstMatch.tap()
        let remove = app.buttons["删除此日程"]
        reveal(remove, in: app); remove.tap()
    }

    func testMailRefreshCancellationRetainsInboxAndFocus() throws {
        let app = launch(seed: true, extra: ["-uitest-tab", "4", "-uitest-mail-fixture", "-aiEndpoint", "http://127.0.0.1:8932/chat/completions"])
        XCTAssertTrue(app.staticTexts["测试学费缴费通知"].waitForExistence(timeout: 30), "刷新后未见罐头邮件(首启迁移可能偏慢)")
        let all = app.segmentedControls.buttons["全部"]
        all.tap()
        XCTAssertTrue(app.staticTexts["测试优惠券推广"].waitForExistence(timeout: 5), "全部必须包含被忽略的推广邮件")
        let refresh = app.buttons["刷新邮件"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: refresh)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        refresh.tap() // 测试传输的第 2 次收取抛 CancellationError。
        let retained = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '保留上次邮件'")).firstMatch
        XCTAssertTrue(retained.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["测试学费缴费通知"].exists)
        XCTAssertTrue(app.staticTexts["测试优惠券推广"].exists)
        refresh.tap() // 第 3 次刷新，在途中切 Tab，实际收取仍应完成。
        tapTab(app, "今日")
        tapTab(app, "邮件")
        XCTAssertTrue(app.staticTexts["测试学费缴费通知"].waitForExistence(timeout: 10))
        app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH '重点'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["测试学费缴费通知"].exists)
        button(app, "邮件账号管理").tap()
        button(app, "测试邮箱").tap()
        let remove = app.buttons["删除此账号"]
        reveal(remove, in: app)
        remove.tap()
    }

    // MARK: 日程:创建 → 持久化 → 编辑 → 删除

    func testScheduleCreatePersistEditDelete() throws {
        let app = launch(seed: true)
        tapTab(app, "日程")

        // 创建
        button(app, "添加日程").tap()
        button(app, "手动添加").tap()
        let titleField = app.textFields["名称(如:高等数学)"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), "日程编辑表单未出现")
        let stamp = Int(Date().timeIntervalSince1970)
        let courseName = "线性代数\(stamp)"
        titleField.tap()
        titleField.typeText(courseName)
        app.buttons["保存"].tap()

        let created = app.staticTexts[courseName]
        XCTAssertTrue(created.waitForExistence(timeout: 8), "创建后列表未出现新日程")

        // 跨启动持久化
        app.terminate()
        app.launch()
        tapTab(app, "日程")
        XCTAssertTrue(app.staticTexts[courseName].waitForExistence(timeout: 8), "重启后日程丢失(持久化失败)")

        // 编辑(改地点)
        app.staticTexts[courseName].tap()
        let locationField = app.textFields["地点(可选)"]
        XCTAssertTrue(locationField.waitForExistence(timeout: 8))
        locationField.tap()
        locationField.typeText("教3-301")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["教3-301"].waitForExistence(timeout: 8), "编辑后未显示新地点")

        // 删除
        app.staticTexts[courseName].tap()
        button(app, "删除此日程").tap()
        XCTAssertFalse(app.staticTexts[courseName].waitForExistence(timeout: 5), "删除后日程仍存在")
    }

    // MARK: 饮食:手动创建 → 删除

    func testDietCreateAndDelete() throws {
        let app = launch(seed: true)
        tapTab(app, "饮食")

        button(app, "添加饮食记录").tap()
        let addItem = app.buttons["添加一项"]
        reveal(addItem, in: app)
        addItem.tap()

        let nameField = app.textFields["食物名"]
        reveal(nameField, in: app)
        XCTAssertTrue(nameField.waitForExistence(timeout: 8), "食物明细编辑未出现")
        let mealName = "自检加餐\(Int(Date().timeIntervalSince1970))"
        nameField.tap()
        nameField.typeText(mealName)
        // 收起键盘,避免遮挡与焦点丢失
        let dismissKeyboard = app.buttons["收起键盘"]
        if dismissKeyboard.waitForExistence(timeout: 3) {
            dismissKeyboard.tap()
        }

        // 热量字段(表单中第一个"0"占位输入框即千卡)
        let kcal = app.textFields.matching(NSPredicate(format: "placeholderValue == '0'")).firstMatch
        reveal(kcal, in: app)
        kcal.tap()
        kcal.typeText("150")
        if dismissKeyboard.exists {
            dismissKeyboard.tap()
        }

        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts[mealName].waitForExistence(timeout: 8), "保存后列表未出现新记录")

        // 删除(编辑页内;表单为懒加载)
        let row = app.staticTexts.matching(NSPredicate(format: "label == %@", mealName)).firstMatch
        reveal(row, in: app)
        row.tap()
        let del = app.descendants(matching: .any)["删除此记录"].firstMatch
        reveal(del, in: app)
        del.tap()
        let leftover = app.staticTexts.matching(NSPredicate(format: "label == %@", mealName)).firstMatch
        XCTAssertFalse(leftover.waitForExistence(timeout: 5), "删除后记录仍存在")
    }

    // MARK: 用药:设置入口 → 创建 → 删除 → 通知规格

    func testSettingsEntryAndMedicationCreateDelete() throws {
        let app = launch(seed: true)

        // 设置入口(今日页右上角齿轮)
        button(app, "设置入口").tap()
        XCTAssertTrue(app.staticTexts["个人资料"].waitForExistence(timeout: 8), "设置页未打开")

        // 用药管理:Form 懒加载,滚动直到入口出现
        let medEntry = app.descendants(matching: .any)["药物与提醒"].firstMatch
        var entryTries = 0
        while !medEntry.exists && entryTries < 6 {
            app.swipeUp()
            entryTries += 1
        }
        XCTAssertTrue(medEntry.waitForExistence(timeout: 4), "设置页未找到「药物与提醒」入口")
        medEntry.tap()
        XCTAssertTrue(app.navigationBars["用药管理"].waitForExistence(timeout: 8), "用药管理未打开")

        // 等列表加载完成(种子药物可见)再点 +
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '维生素D'")).firstMatch.waitForExistence(timeout: 8), "用药列表未加载")
        button(app, "添加药物").tap()
        let nameField = app.textFields["药名(如 阿莫西林)"]
        if !nameField.waitForExistence(timeout: 8) {
            print("===MED SHEET DEBUG===")
            print(app.debugDescription)
            print("===MED SHEET END===")
        }
        XCTAssertTrue(nameField.waitForExistence(timeout: 4), "药物编辑表单未出现")
        let medName = "阿司匹林\(Int(Date().timeIntervalSince1970))"
        nameField.tap()
        nameField.typeText(medName)
        let dosageField = app.textFields["每次剂量(如 1 片 / 5ml)"]
        dosageField.tap()
        dosageField.typeText("1片")
        // 用默认时间添加一个服药时点
        let addTime = app.buttons["确认添加该时间"]
        reveal(addTime, in: app)
        addTime.tap()
        app.buttons["保存"].tap()

        XCTAssertTrue(app.staticTexts[medName].waitForExistence(timeout: 8), "保存后列表未出现新药物")

        // 删除
        app.staticTexts[medName].tap()
        let deleteMed = app.buttons["删除此药物"]
        reveal(deleteMed, in: app)
        deleteMed.tap()
        XCTAssertFalse(app.staticTexts[medName].waitForExistence(timeout: 5), "删除后药物仍存在")
    }

    // MARK: 邮件:添加账号错误路径(不可达服务器)

    func testMailAccountErrorPath() throws {
        let app = launch(seed: true)
        tapTab(app, "邮件")

        // 账号可能已有历史数据(空状态按钮只在无账号时出现),统一走齿轮菜单
        button(app, "邮件账号管理").tap()
        let addEntry = app.buttons["添加邮箱账号"].firstMatch
        XCTAssertTrue(addEntry.waitForExistence(timeout: 8), "未找到添加邮箱账号入口")
        addEntry.tap()
        let emailField = app.textFields["邮箱地址(如 zhangsan@stu.xxx.edu.cn)"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 8), "邮箱表单未出现")
        emailField.tap()
        emailField.typeText("probe@stu.invalid-test.edu.cn")
        let hostField = app.textFields["IMAP 服务器(如 imap.xxx.edu.cn)"]
        hostField.tap()
        hostField.typeText("imap.invalid-test-host.example")
        let pw = app.secureTextFields["授权码 / 邮箱密码"]
        pw.tap()
        pw.typeText("wrong-pass")

        button(app, "测试连接").tap()
        // 不可达域名应在短时间内失败(而非通过)
        let failText = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '✗'")
        ).firstMatch
        XCTAssertTrue(failText.waitForExistence(timeout: 45), "连接不可达服务器未按预期报错")
        app.buttons["取消"].tap()
    }

    // MARK: HealthKit:授权弹窗 → 隔离种子数据 → 真实数据流

    func testHealthKitAuthSeedAndReadFlow() throws {
        let app = launch(seed: true, extra: ["-selftest", "-selftest-hk-seed", "-aiEndpoint", "http://127.0.0.1:8931/v4/chat/completions"])

        allowHealthIfPresented(app)
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20), "授权流程后 App 失去响应")
        tapTab(app, "运动")
        allowHealthIfPresented(app)
        let moveLabel = app.staticTexts["活动能量"].firstMatch
        reveal(moveLabel, in: app)
        XCTAssertTrue(moveLabel.waitForExistence(timeout: 15), "健康页未显示活动能量卡")
    }
}
