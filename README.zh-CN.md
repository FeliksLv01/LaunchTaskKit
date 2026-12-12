# LaunchTaskKit

LaunchTaskKit 是一个轻量的 Swift 启动任务调度库，通过宏完成自动注册，支持主线程同步任务、可跟踪的异步任务、生命周期阶段、优先级、RunLoop 空闲调度和启动来源补充。

## 环境要求

- iOS 15.0+
- macOS 12.0+
- Swift 6.0+

## Swift Package Manager

仅支持 SwiftPM。要使用当前代码中的实例 API，可添加本地包并链接 `LaunchTaskKit` 产品。

```swift
.package(path: "../LaunchTaskKit")
```

每个使用宏的目标都需要在 Other Swift Flags 中启用 `-enable-experimental-feature SymbolLinkageMarkers`，或添加 `swiftSettings: [.enableExperimentalFeature("SymbolLinkageMarkers")]`。SwiftPM 从源码编译宏。各模块需在 `start()` 前完成链接和加载。扫描器跳过 dyld 共享缓存，读取其余镜像的 `__DATA_CONST,__launch_task`。

## 快捷宏

每个快捷宏固定一个阶段，和 `@LaunchTaskEntry(phase: ...)` 共用注册、签名检查和 Fix-it。默认在主线程同步执行，可省略括号。五个宏都支持 `id`、`execution`、`priority` 和 `dependencies`。

| 快捷宏 | 阶段 |
| --- | --- |
| `@BootstrapTask` | `.bootstrap` |
| `@LaunchTask` | `.launch` |
| `@ActiveTask` | `.active` |
| `@IdleTask` | `.idle` |
| `@FirstFrameIdleTask` | `.firstFrameIdle` |

```swift
import LaunchTaskKit

@BootstrapTask
struct LoggerTask {
    func launch() { Logger.configure() }
}

@IdleTask(execution: .background, priority: .low)
struct CacheTask {
    nonisolated func launch() async throws {
        try await CacheService.prepare()
    }
}
```

## 从 0.0.x 迁移

将继承 `LaunchTask` 或 `AsyncLaunchTask` 的类型改为非泛型 struct 或 final class，把 `override class func launch()` 改为实例方法。类型要能同步、无参且不抛错地初始化。三种入口都支持 `throws`。框架在派发后执行任务时才创建实例，长期监听由应用持有的服务管理。

```swift
import LaunchTaskKit

// AppContracts
extension LaunchTaskID {
    public static let network: Self = "network.configure"
    public static let account: Self = "account.restore"
}

// NetworkKit
@LaunchTaskEntry(id: .network, phase: .bootstrap)
struct NetworkTask {
    func launch() {
        NetworkMonitor.shared.start()
    }
}

// AccountKit
@LaunchTaskEntry(id: .account, phase: .launch, execution: .background, priority: .high, dependencies: [.network])
struct RestoreTask {
    nonisolated func launch() async throws {
        try await AccountService.restore()
    }
}

// App
@LaunchTaskEntry(phase: .launch, execution: .mainActorAsync, priority: 150, dependencies: [.account])
final class ProfileTask {
    func launch() async throws {
        try await ProfileViewModel.shared.refresh()
    }
}
```

各业务模块导入公共契约模块，示例中的服务由应用提供。阶段从 `.head`、`.main`、`.sub`、`.firstScreenIdle` 分别改名为 `.bootstrap`、`.launch`、`.active`、`.firstFrameIdle`，`.idle` 保持不变。

## 执行方式

在宏里直接写 `execution` 的枚举值。宏自动添加对应的协议遵循，缺少方法时提供 Fix-it。公共类型的方法也需要声明为 public。

| execution | 实例方法 | 调度方式 |
| --- | --- | --- |
| `.mainActor`（默认） | `func launch() throws` | 主线程同步，宏补充 @MainActor |
| `.mainActorAsync` | `func launch() async throws` | 主线程异步，宏补充 @MainActor |
| `.background` | `nonisolated func launch() async throws` | Task.detached，任务类型需符合 Sendable |

在入口里直接 await 实际工作。自行创建且未等待的 Task 会让计时提前结束，下游任务也会提前放行。可通过 `LaunchTaskInfo.execution` 读取执行方式。

## Launcher

宿主在 MainActor 上持有 Launcher。事件元数据使用 `LaunchTaskID` 和 `LaunchTaskPriority`，通过 `.rawValue` 读取字符串和整数。

```swift
let launcher = Launcher { event in
    switch event {
    case .taskFinished(let result):
        print(result.task.identifier, result.queueDuration, result.duration)
    case .taskSkipped(let task, let reason):
        print(task.identifier, reason)
    default:
        break
    }
}
launcher.start()                    // .bootstrap, .launch, .idle
launcher.updateSource(.shortcut("compose"))
// 宿主首次进入活跃状态时
launcher.trigger(.active)
// 宿主确认首帧已显示后，在下一次空闲时派发
launcher.trigger(.firstFrameIdle)
```

- 每轮启动中各阶段仅触发一次，更新来源不会重启任务。两个空闲阶段合计每次主 RunLoop 空闲时派发一个任务。
- 任务必须等到所属阶段触发且全部依赖成功。宿主若未触发后续阶段，依赖这些阶段的任务会持续等待。无关任务照常执行。
- ID 支持字符串字面量，默认使用类型反射全名。重复 ID 保留首个注册项。缺失依赖和环路在派发前通过 `.taskSkipped` 报告。失败或跳过的任务会导致下游跳过。
- 同阶段已就绪任务按优先级降序派发，同级按注册顺序。支持 `.high`（100）、`.normal`（默认 0）、`.low`（-100）或整数字面量。优先级不影响 Swift TaskPriority，也不保证完成顺序。
- 时间偏移量以启动为原点，单位为秒。`queueDuration` 从派发计到实际执行，`duration` 从实例初始化计到返回或抛错，包含挂起时间。依赖等待发生在派发之前。
- `reset()` 停止后续派发，请求取消异步任务并忽略迟到结果。执行副作用前应检查取消状态。下次启动会重新扫描。

## 测试与发布

使用 Python 3.11+、Xcode、xcbeautify 和 iOS 模拟器。数字版本标签需通过 GitHub Actions 的两组测试才能创建 Release。

```sh
python3 Scripts/test.py macros
python3 Scripts/test.py ios
```

## License

[MIT](LICENSE)
