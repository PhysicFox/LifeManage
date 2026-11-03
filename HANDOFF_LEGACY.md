# 生活管家 iOS App — 开发交接文档

> 交接时间:2026-11-04 ｜ 交接原因:原 AI 会话 token 不足,由其他 AI 接手
> 本文档面向**接手的 AI/开发者**,包含全部上下文、环境陷阱与待办。

---

## 1. 项目是什么

用户的个人生活管理 iOS App(暂定名「生活管家」,用户想好名字后要改),纯本地、无服务器、中文界面。功能:

| Tab | 功能 |
|---|---|
| 今日 | 热量缺口/盈余环、总消耗(静息+活动)、三大营养素进度、今日用药一键已服/跳过、今日日程、活动环概览、右上角 ⚙️ 设置入口 |
| 日程 | 周选择条 + 日视图时间轴 + 周视图网格;三种录入:手动 / **AI 识别课表截图或一句话** / 导入系统日历 |
| 饮食 | 拍照/相册 + 文字 → 智谱 GLM 视觉模型估算热量与蛋白/碳水/脂肪 → 逐项可改后入库;近 7/30/90 天统计(柱状图+目标线、营养素堆叠图、占比环图) |
| 健康 | 运动:健身活动圆环、活动能量/锻炼时长/步数图表、最近锻炼;身体:睡眠阶段、心率、静息心率、HRV、血氧、呼吸、体重(可写回健康 App)、体脂、饮水 |
| 邮件 | 自研 IMAP 客户端直连邮箱(学校/企业+Outlook 预设),AI 按「学业事务+账单缴费」筛重点;只上传发件人+主题+摘要 |
| 设置 | (今日页 ⚙️ 进入)个人资料、营养目标、AI Key(钥匙串)、用药管理(每日固定时间提醒+历史)、健康授权 |

**用户画像**:iOS 开发完全新手,操作指引要一步步写;中文交流。

## 2. 技术决定(用户已确认,勿改)

- 原生 SwiftUI,iOS 17+,SwiftData 本地存储,Swift Charts,纯本地无 iCloud
- AI = 智谱 GLM(bigmodel.cn),OpenAI 兼容协议;视觉 glm-4.5v / 文本 glm-4-flash;Key 存 iOS 钥匙串
- 签名 = 免费个人 Apple ID(7 天重签);用药 = 每天固定时间模式
- 健身/手表数据统一走 HealthKit(苹果不开放健身 App 直接接口)
- 邮件 = IMAP 直连(iOS 沙盒禁止读系统邮件/网易邮箱大师,已向用户解释,IMAP 是等价方案)

## 3. 当前状态(2026-11-04 凌晨)

✅ **已编译通过**(真机+模拟器双目标 BUILD SUCCEEDED,0 错误 0 并发警告)
✅ **已安装到用户真机**(iPhone 15 Pro Max,数据保留)——用户确认过 App 能运行,但反馈过"健康页卡"和一次崩溃(均已修复,**修复后版本用户尚未确认**)
✅ 本地逻辑冒烟测试 **64/64**;模拟器 UI 自动化回归 **5/5**;模拟器自检探针 **23/24**(唯一 FAIL = HK 种子写入授权竞态,见 §6)

## 4. 环境与构建(重要陷阱)

- **Xcode 26.6** 位于 `/Applications/Xcode.app`;`xcode-select` 仍指向 CLT,所有 xcodebuild/xcrun 命令需带:
  `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`(DevChecks 脚本已自动处理)
- **真实 Team ID = `7S6LC932FZ`**(从描述文件 application-identifier 读出;证书括号里的 48FSMDKL34 **不是** Team ID!)
  真机构建:`xcodebuild -sdk iphoneos DEVELOPMENT_TEAM=7S6LC932FZ CODE_SIGN_STYLE=Automatic build`
- Bundle ID = `com.avakw1.lifemanager`(原名 com.lifemanager.app 被他人占用,已改)
- 用户真机:iPhone 15 Pro Max(iPhone16,2),devicectl id `2ADC5F3D-5373-538E-9D7D-6159F92BA678`
- iOS 26.5 模拟器运行时已下载;模拟器「iPhone 17」可用于测试
- 用户磁盘曾紧张(40G→装完 Xcode 剩 30G+),注意别堆构建产物

### 测试命令(在 LifeManager/ 目录)
```bash
DevChecks/run_checks.sh   # 本地逻辑冒烟 64 项(裸 swiftc,剥 @Model 宏——CLT/裸编译无法加载 SwiftData 宏插件,只有 xcodebuild 可以)
DevChecks/verify.sh       # 双目标构建验证(免签名免手机)
xcodebuild test -project LifeManager.xcodeproj -scheme LifeManager \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build/test   # UI 回归 5 项(需先起 mock: python3 /tmp/mock_ai_server.py 8931,脚本本体在 DevChecks 同级的临时目录,永久副本: DevChecks/mock_ai_server.py)
```

## 5. 代码结构

```
LifeManager/
├── LifeManager.xcodeproj        # 手写 pbxproj(objectVersion 70,同步文件夹组)+ 共享 scheme(含 UI 测试目标)
├── LifeManager/                 # App 源(同步组,加文件无需改 pbxproj)
│   ├── LifeManagerApp.swift     # 入口 + Persistence.container + SelfTest 钩子
│   ├── Models/Models.swift      # ScheduleItem/MealRecord(+FoodItem)/Medication/MedicationLog/MailAccount + 枚举
│   ├── Services/
│   │   ├── AIService.swift      # GLM 客户端 + 邮件分类 DTO + MailRules 本地兜底
│   │   ├── IMAPService.swift    # 自研 IMAP(NWConnection+TLS;解析器/RFC2047/GBK/摘要是纯函数可测)
│   │   ├── HealthKitService.swift # 全部 HK 读取 + activitySummaryComponents(calendar 回归点!)
│   │   ├── NutritionEngine.swift # BMR/缺口/目标
│   │   ├── NotificationService.swift # 用药提醒
│   │   └── CalendarService.swift # 系统日历导入
│   ├── Support/                 # Theme/Extensions/Keychain/ImageStore+相机/MedicationSpecs/Concurrency(SelfTest/UITest 也在: SelfTest.swift)
│   └── Views/                   # RootTabView(5 Tab) + Today/Schedule/Diet/Health/Mail/Settings
├── LifeManagerUITests/          # XCUITest 回归(5 用例,见 §6)
├── DevChecks/                   # run_checks.sh / verify.sh / make_icon.swift / LogicSmokeMain.swift
└── README.md                    # 用户侧安装使用说明
```

## 6. 血泪陷阱清单(接手必读,全部真实踩过)

1. **HKQuery 活动摘要谓词**:DateComponents **必须带 .calendar**,否则 NSException "Date components require a calendar" 真机崩溃。已封装 `HealthKitService.activitySummaryComponents()`,回归断言在自检探针。
2. **HK 不可写类型**:`appleExerciseTime`/`basalEnergyBurned` 是 Apple 专有,放进 requestAuthorization 的 share 集合会直接 NSException 崩溃。
3. **HKError.Code 枚举 case 保留 error 前缀**:`.errorAuthorizationNotDetermined`(不是 `.authorizationNotDetermined`)。
4. **HKUnit 无 kilometer()/kilogram()**:用 `HKUnit(from: "km")` / `HKUnit(from: "kg")`;HKWorkoutActivityType 用 `.flexibility`/`.snowSports`(无 stretching/skiingSports)。
5. **SwiftUI 多 .sheet 歧义**:同视图挂多个 sheet 修饰符会互相打架(曾导致点"添加药物"弹出别的编辑器)。已全部改为**单 sheet + 路由枚举**(ScheduleRoute/DietRoute/MedicationListView.EditorRoute),新增弹层务必沿用此模式。
6. **SwiftUI Form/List 懒加载**:XCUITest 断言屏幕外元素前必须 swipeUp(测试脚本已内置滚动循环)。
7. **裸 swiftc 无法加载 SwiftData 宏插件**(连 DEVELOPER_DIR 都不行),本地测试脚本用剥 @Model 的副本方案;SwiftData 真实验证在模拟器自检(-selftest)里做。
8. **simctl launch 参数不进 UserDefaults 参数域**,要读 ProcessInfo.arguments(测试钩子已直接读)。
9. **actool 硬依赖模拟器运行时**(无运行时连真机构建都失败);已装 iOS 26.5。
10. **HKActivitySummary 的 Goal 属性非可选**;summary 属性名是 appleStandHours(复数),但 **HKQuantityTypeIdentifier 无 .appleStandHours**(已从读取列表移除)。
11. withTimeout 任务组超时后要**先取消底层连接再抛错**,否则等待续体导致死锁(已修,IMAPService)。
12. 自检/种子/aiEndpoint 覆盖均带 **#if DEBUG 门禁**,Release 不可触发;不要解除。

## 7. 测试基础设施说明

- **自检探针**:App 以 `-selftest` 启动 → 顺序验证 HK 查询/SwiftData 读写(内存库)/EventKit 写读删(模拟器内,写后即删)/AI 全链路(需 `-aiEndpoint http://127.0.0.1:8931/v4/chat/completions` + mock 服务器,见 §4)/通知规格/JSON 容错 → 报告写 Documents/selftest-report.txt。HK 种子写入需加 `-selftest-hk-seed`(仅 DEBUG+模拟器;当前有授权竞态 FAIL,见 §8)。
- **UI 测试**(LifeManagerUITests.swift):种子参数 `-uitest-seed`、指定 Tab `-uitest-tab 0..4`;测试名用时间戳唯一化保证幂等(App 数据跨重装保留)。
- **mock AI 服务器**:DevChecks/mock_ai_server.py(启动: python3 DevChecks/mock_ai_server.py 8931),按 prompt 关键词(营养分析师/日程助手/邮件分拣)返回对应 JSON,并把 Authorization 头记到 /tmp/mock_ai_log.txt。若需重建见 git/本文件 §7 描述。

## 8. 已知问题 / 待办(优先级排序)

1. **用户未确认事项**(醒来后要问):真机新版本是否还闪退/流畅度;HK 授权后健康页是否有真实数据;邮箱实测。
2. **HK 种子写入竞态**:UI 测试点"允许"与探针保存存在时序问题 → 自检报告 "HK 种子数据写入 | Not authorized"。含义 = 自动化未完成"授权后真实数据流"验证(读路径与谓词回归已验证)。可在探针中改用 store.authorizationStatus 轮询+更稳健的弹窗按钮匹配,或干脆留给真机人工验证。
3. **学校邮箱 IMAP 实连未测**(需用户授权码):邮件 Tab → 添加账号 → 测试连接。Outlook 个人账号 IMAP 已被微软关闭(App 内有提示)。
4. **App 改名**:用户想好后改 Build Settings 的 INFOPLIST_KEY_CFBundleDisplayName + scheme 显示名。
5. 可选增强:数据导出备份(JSON)、HK 写入尝试若做需注意 §6.2、用药复杂周期(隔天/按疗程)。

## 9. 与用户的约定

- 更新 App = Xcode 覆盖安装(数据保留);绝不删除 App 重装(纯本地数据会丢)
- 不向用户真实健康/日历写测试数据;不发真实邮件;测试全部用隔离模拟器
- AI 热量估算 ±20% 起步属正常,App 内已声明"仅供参考,不构成医疗建议"
