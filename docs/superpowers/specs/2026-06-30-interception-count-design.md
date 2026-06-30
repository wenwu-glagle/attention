# 拦截熄屏计数 — 今日次数菜单项

## 背景

Attention 是 macOS 菜单栏应用：idle 到达系统熄屏阈值时拍照检测在场，检测到人脸则持有 power assertion 保持唤醒（拦截熄屏），否则让系统睡眠。

用户希望在状态菜单中新增一条，显示"今天实际拦截了几次熄屏"，每天本地午夜清零。

## 目标与非目标

- **目标**：菜单新增"今日拦截熄屏：N 次"行；计数跨 app 重启保留（同一天）；本地午夜换日清零。
- **非目标**：不统计历史；不做趋势/图表；不主动推送通知；不在 holding 期间的 reassess 重复确认上计数。

## 计数定义

一次"拦截熄屏"= `.checking → .holding` 的转换，且该次 check 由 `sleepReached` 事件触发（idle 到达熄屏阈值）。

**不计**：`reassessElapsed`（holding 期间每 120s 重新确认人脸）触发的 `.checking → .holding`，属同一次在场时段的重复确认。

## 方案

方案 A：独立 `InterceptionCounter` + 协调器回调。

### 1. 计数单元 `InterceptionCounter`

新增 `Sources/InterceptionCounter.swift`：

```swift
final class InterceptionCounter {
    private let storage: CounterStorage
    private let now: () -> Date
    private let calendar: Calendar
    private let lock = NSRecursiveLock()

    init(storage: CounterStorage, now: @escaping () -> Date, calendar: Calendar = .current)

    var todayCount: Int { get }   // 读取时若存储日期≠今天则先归零（懒清零）
    func increment()              // +1，写入前同样懒清零
    func reset()                  // 测试钩子
}

protocol CounterStorage {
    func readCount() -> Int
    func readDate() -> Date?
    func write(count: Int, date: Date)
}
```

- **懒清零**：`todayCount`/`increment()` 内部先比较存储日期与"今天"（`calendar.startOfDay`），不同则 count 归 0 再继续。无需定时器，app 长期运行跨午夜也正确；启动同样走此路径，自然处理"重启跨日"。
- **注入依赖**：`storage` 协议 + `now` 时钟注入，单测可用假存储 + 固定日期。生产实现用 UserDefaults 的 `CounterStorage`。
- **并发**：`NSRecursiveLock` 保护 count/date 的读改写（`increment` 可能来自 coordinator 回调线程，`todayCount` 来自主线程）。
- **首次运行**：`readDate()` 返回 nil → 视为不是今天 → 显示 0。

### 2. 协调器回调

`AppCoordinator` 新增：

```swift
var intercepted: (() -> Void)?
private var lastCheckTrigger: AppEvent?
```

在 `apply(_:)` 内（已被锁保护）：

```swift
let next = StateMachine.transition(from: state, on: event)
if next == .checking && state != .checking {
    lastCheckTrigger = event
}
if next == .holding && state == .checking && lastCheckTrigger == .sleepReached {
    intercepted?()
}
guard next != state else { return }
state = next
...
```

`lastCheckTrigger` 仅在进入 `.checking` 时记录触发事件；合法来源为 `.sleepReached` 与 `.reassessElapsed`，其余保持 nil 不计。回调模式与现有 `checkCompleted` 一致。

### 3. UI 接入

`MenuBarController`：

- `init` 新增 `counter: InterceptionCounter` 参数。
- 新增 `interceptionItem: NSMenuItem!`，置于 `displaySleepItem` 之后、分隔符之前。
- `interceptionTitle()` 读 `counter.todayCount`，格式化 `interception.format`。
- `coordinator.intercepted = { [weak self] in self?.counter.increment() }`。
- `menuNeedsUpdate` / `handleStateChange` 刷新 `interceptionItem.title`。

菜单结构：
```
状态: …
上次检测: …
熄屏: …
今日拦截熄屏: N 次        ← 新增
─────────────────
```

`AppDelegate`：构造 `InterceptionCounter`（UserDefaults 存储 + `{ Date() }`），传入 `MenuBarController`；为 coordinator 接 `intercepted` 回调。

**刷新策略**：计数变化不主动 push；打开菜单时 `menuNeedsUpdate` 必刷新，跨午夜清零由此自然触发。

### 4. 本地化

- `zh-Hans`: `"interception.format" = "今日拦截熄屏：%d 次";`
- `en`: `"interception.format" = "Sleeps intercepted today: %d";`

## 错误处理

- UserDefaults 不抛错：读不到则 count=0 / date=nil。
- 并发：counter 内部锁保护。
- 日期比较用注入 Calendar 的 `startOfDay`，跨时区/夏令时由系统正确处理。

## 测试

`Tests/InterceptionCounterTests.swift`（新建）：
- 同日多次 `increment()` → 累加正确。
- `now()` 跨到次日 → `todayCount` 归 0；再 `increment()` 从 1 起。
- 首次读（date=nil）→ 0。
- 假存储验证 `write(count:date:)` 调用正确。

`Tests/AppCoordinatorTests.swift`（补充）：
- `sleepReached` → `checkResult(true)` → `intercepted` 触发一次。
- `reassessElapsed` → `checkResult(true)` → 不触发。
- 两次 `sleepReached`→`checkResult(true)`（中途 inputResumed）→ 触发两次。

UI 层不加单测（项目现状 UI 无测试，逻辑压在可测的 counter/coordinator）。

## 涉及文件

- 新增 `Sources/InterceptionCounter.swift`
- 改 `Sources/AppCoordinator.swift`（intercepted 回调 + lastCheckTrigger）
- 改 `UI/MenuBarController.swift`（新菜单项 + 接线）
- 改 `App/AttentionApp.swift`（构造 counter、注入、接线）
- 改 `Resources/zh-Hans.lproj/Localizable.strings`、`Resources/en.lproj/Localizable.strings`
- 新增 `Tests/InterceptionCounterTests.swift`
- 改 `Tests/AppCoordinatorTests.swift`
- 改 `project.yml` / xcodeproj（新增文件需纳入 target；项目用 XcodeGen）
