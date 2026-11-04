# MyDays — iOS 个人生活管理 App

一款**数据完全保存在本机**的 iOS 生活管理 App：每周课程/日程可视化、AI 饮食热量估算、基于 Apple 健康的能量收支、用药提醒、计划本，以及一个可执行全模块操作的 AI 助手（DeepSeek 总控）。

> 隐私说明：所有记录仅存于手机本地（SwiftData，无 iCloud）。使用 AI 功能时，当次输入的文字/照片/邮件摘要会发送给你自行配置的智谱或 DeepSeek 官方接口；邮箱功能由 App 直连 IMAP 服务器。API Key 只存钥匙串，**不要提交到仓库**。

> 开发交接文档见 [HANDOFF.md](HANDOFF.md)（Codex）与 [HANDOFF_GLM_20261104_014232.md](HANDOFF_GLM_20261104_014232.md)（GLM，最新），历史记录在 [HANDOFF_LEGACY.md](HANDOFF_LEGACY.md)。

---

## 功能总览

| 模块 | 功能 |
|---|---|
| **今日** | 热量缺口/盈余环、总消耗（静息+活动）、三大营养素进度、今日用药（一键已服/跳过）、今日日程、活动环概览 |
| **日程** | 周选择条 + 日视图时间轴 + 周视图网格（课程色块、当前时刻红线）；学期周次范围（如第 9–12 周）、单次跳过/调课、多选删除；添加方式：手动 / AI 识别课表截图或一句话 / 导入系统日历 |
| **计划本** | 当天/本周待办；未定时间清单、具体时段、每天/每周重复、逐周期勾选完成，与日程同一条记录 |
| **饮食** | 拍照/相册 + 文字描述 → AI 估算热量与蛋白/碳水/脂肪 → 核对入库；餐前/餐后对比估算；地点与花费；近 7/30/90 天统计 |
| **运动** | 周/月锻炼回顾、逐次锻炼详情（距离/配速/来源）、活动圆环、活动能量/时长/步数 |
| **用药** | 每天 / 每周指定日 / 每隔 N 天 + 疗程起止日期；本地通知提醒，通知上可直接「✓ 已服用 / 跳过」并记录历史 |
| **AI 助手** | DeepSeek 总控：对话 + 「执行指令」双模式；15 种操作覆盖日程/计划本/用药/饮食/设置，自动执行类即时回执，修改/删除类生成待核对卡片 |
| **邮件** | IMAP 直连（学校/企业邮箱、163/126、QQ、Outlook 预设），AI 按「学业与事务 + 账单与缴费」筛选重点邮件；AI 失败自动退回本地关键词；密码存钥匙串 |
| **能量历史** | 7/30/90 天按日/周/月周期查看热量收支，逐日明细注明数据来源（健康实测/医院实测参考/公式估算） |

### 能量口径

- 消耗 = 基础代谢（优先 Apple Watch 静息能量；可切换 Mifflin-St Jeor 公式或医院实测值）+ 活动能量
- 基础代谢参考值变化带生效时间快照（`EnergySettingsRecord`），新值不回写旧日期；启用快照前的历史日期如按当前设置回算会明确标注
- **当天未结束时，公式/实测类"全天估算"按当日已过比例折算**——凌晨不会把全天预估当作当日实际消耗；HealthKit 实测值（当日真实累计）不折算
- 无饮食记录的日子不显示缺口数字，明确区分「未记录」与「0 摄入」

---

## 技术栈

- **SwiftUI**（iOS 17.0+，Swift 5，无第三方依赖）
- **SwiftData** 本地存储（仅本机，增量式迁移：新字段全部带默认值）
- **HealthKit**（只读为主）、**EventKit**（日历导入）、**UserNotifications**
- **AI**：智谱 GLM（`glm-4.7-flash` 文本 / `glm-4.6v-flash` 视觉）+ DeepSeek（助手总控固定使用）；Key 存钥匙串，两家隔离
- **IMAP**：自实现客户端（`NWConnection` + TLS、字面量协议、RFC2047、GBK/GB18030 解码），无第三方邮件库

## 环境要求

- Mac + **Xcode 16 及以上**（模拟器与真机均需）
- iOS 17+ 真机体验完整功能（健康/健身数据在模拟器上不可用）
- 免费 Apple ID 即可安装到真机（签名 7 天有效，重跑一次 Run 续期；每账号最多 3 个 App）

## 快速开始

```bash
git clone <your-fork-url>
open LifeManager.xcodeproj
```

1. **Signing & Capabilities** → 选择你自己的 Team，勾选 Automatically manage signing
2. Bundle ID 为 `com.avakw1.lifemanager`；如是覆盖安装已有数据的老用户请保持不变，其他开发者可按需修改
3. 选目标设备 → Run；首次启动依次授权：健康、通知、日历、相机
4. 在 App 内「设置 → AI 设置」配置智谱/DeepSeek Key 并测试连接（Key 仅存钥匙串）

## 测试与质量保障

所有测试**只用隔离数据**：fixture 只创建本次自有的数据、绝不删除任何已有记录；涉及数据库的测试使用内存容器（`-uitest-in-memory`）；启动参数均限定 `#if DEBUG && targetEnvironment(simulator)`。

```bash
# 1) 核心逻辑断言（无需模拟器；SwiftData @Model 剥离后用 macOS swiftc 编译）
bash DevChecks/run_checks.sh          # 当前 221 项断言全过

# 2) 双目标构建验证（模拟器 + 真机 SDK，无需签名）
bash DevChecks/verify.sh

# 3) UI 全量回归（23 项 XCUITest；建议专用模拟器，避免污染日常设备）
python3 DevChecks/mock_ai_server.py 8931 &     # AI 走本地 mock，不触达真实服务
xcodebuild test -project LifeManager.xcodeproj -scheme LifeManager \
  -destination 'platform=iOS Simulator,id=<你的专用模拟器UDID>' \
  -derivedDataPath /tmp/MyDaysBaseline -parallel-testing-enabled NO CODE_SIGN_IDENTITY=-
```

**应用内自检探针**（模拟器、DEBUG 构建；报告写入 Documents/selftest-report.txt）：

| 启动参数 | 验证内容 |
|---|---|
| `-selftest` | HealthKit 查询、SwiftData 读写、EventKit 写读删、AI mock 全链路、通知规格 |
| `-assistant-tx-selftest` | 助手执行器事务边界（46 项）：保存失败注入→回滚无副作用、附件/通知/偏好仅在提交后生效、重复确认拦截、删除意图与目标核对、单次/整组范围、同名歧义拒绝、非法参数禁止回退 |
| `-assistant-energy-selftest` | 助手设置类操作与能量口径 |
| `-meal-selftest` / `-ai-selftest` / `-workout-selftest` | 饮食 / AI 连接 / 锻炼统计专项 |

## 架构要点（改代码前请先读）

- **助手执行器事务边界**（`Services/AssistantActionStore.swift`）：三阶段——① 变更阶段整体在回滚边界内（阶段内无任何 `try fetch`）② `context.save()`（失败 → rollback → 抛错）③ 副作用只在提交成功后执行：附件文件清理、通知同步（不抛错，失败退快照）、UserDefaults/学期设置写入。`apply(..., commit:)` 参数可注入保存失败用于测试。
- **助手操作校验**（`Support/AssistantActionPolicy.swift`）：模型只提议，执行前用本轮原话与真实数据二次校验——删除意图门（动词+否定式排除）、目标名称与原话一致性、日期须与原话显式日期一致（`userStatedDates` 解析今天/明天/M月d日等，弱表达不参与判定）、同名歧义拒绝、重复日程默认仅删指定一次（skipDates），整组删除须双重授权且确认卡写明范围；非法参数**禁止回退为其他目标**。
- **能量引擎**（`Support/EnergyHistoryEngine.swift` + `Services/NutritionEngine.swift`）：来源优先级 健康→实测→公式；快照按 `effectiveAt` 匹配历史；当天估算折算见上文口径。
- **通知队列**（`Services/NotificationService.swift`）：串行同步避免快速编辑互相覆盖；iOS 64 条上限内优先最近提醒，`med-` 前缀统一管理。
- **邮件**（`Services/IMAPService.swift`）：连接/问候/发送分级超时；重点邮件决策持久化（`KnownMail`），刷新中断保留上次结果。
- **计划本**（`Support/PlannerEngine.swift`）：周期判定与完成记录（`PlanCompletion`）逐周期保存，修改重复日程时完成记录跟随迁移。

## 项目结构

```
LifeManager/
├── LifeManager.xcodeproj
├── LifeManager/
│   ├── LifeManagerApp.swift          # 入口 + SwiftData 容器（支持 -uitest-in-memory 内存库）
│   ├── Models/Models.swift           # 全部 SwiftData 模型（日程/餐食/用药/邮件/计划完成/聊天/能量快照）
│   ├── Services/
│   │   ├── AIService.swift           # 智谱/DeepSeek 客户端（Key 钥匙串、DEBUG 端点覆盖）
│   │   ├── AssistantService.swift    # 助手提示词（全模块上下文注入）与结构化意图解析
│   │   ├── AssistantActionStore.swift# 助手操作执行器（三阶段事务）
│   │   ├── HealthKitService.swift    # 健康/锻炼数据读取
│   │   ├── NutritionEngine.swift     # BMR/缺口/目标计算（含当天折算）
│   │   ├── NotificationService.swift # 用药提醒队列同步
│   │   ├── IMAPService.swift         # 自实现 IMAP 客户端
│   │   ├── CalendarService.swift     # 系统日历导入
│   │   └── SpeechService.swift       # 中文语音转文字
│   ├── Support/                      # AssistantActionPolicy / EnergyHistoryEngine / PlannerEngine
│   │                                 # MedicationSpecs / Keychain / ImageStore / SelfTest 等纯逻辑层
│   └── Views/                        # Today / Schedule / Diet / Health / Mail / Assistant / Settings
├── LifeManagerUITests/               # 23 项 XCUITest 全量回归
├── DevChecks/                        # run_checks.sh / verify.sh / mock_ai_server.py / make_icon.swift
├── Docs/                             # 验证记录
└── HANDOFF*.md                       # 开发交接（按文件头时间顺序阅读）
```

## 开发约定（给贡献者）

1. **数据安全红线**：任何测试代码不得删除非本次生成的数据；fixture 只创建、只标记自有种子；不得向真实健康/日历写入测试数据（日历写后立即删）；不得卸载/擦除用户已有设备。
2. **改动涉及助手执行/删除逻辑时**：必须在 `-assistant-tx-selftest` 探针与 `run_checks.sh` 中补充针对性断言（成功、保存失败注入、重复确认、歧义拒绝），并如实记录未覆盖项。
3. 提交前最低验证：`bash DevChecks/run_checks.sh && bash DevChecks/verify.sh`；改动 UI/助手流程需跑相关 UI 测试（mock 服务先起）。
4. 不要把任何 API Key、邮箱授权码、真实用户数据提交进仓库；`.gitignore` 应排除 `/build`、`/tmp` 产物与 selftest 报告。

## 已知限制

- AI 热量估算误差通常 ±20% 起（混合菜与油脂尤甚）；文字描述越具体越准，AI 结果仅供参考、不构成医疗建议
- 周视图网格显示 06:00–24:00，06:00 前开始的日程贴顶显示
- iOS 通知上限 64 条：长期不打开 App 时，自定周期用药提醒可能排满；打开 App 会自动补齐队列
- 个人 Outlook 账号因微软逐步关闭普通密码 IMAP 可能无法直连；163/126/QQ 需在网页邮箱生成授权码
- 免费签名 7 天到期需连 Mac 续期
