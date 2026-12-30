# VPN 扩展内存排查

在 v0.1.2 上发现两处可以减少的临时分配。自动探测 200 轮后活跃堆增加 301 KiB，前 40 轮增加 167 KiB，后 160 轮增加 134 KiB。100 次启停后的堆大小有升有降，关闭时协程数保持稳定。样本没有证实泄漏，也无法排除缓慢增长。早期版本没有保存退出时的内存数值，无法据此认定历史断线由这两处问题或 Go 内存泄漏导致。

## 系统回收和应用泄漏如何区分

旧版将 `LowMemoryKill`、`SwapFull` 和 `OomKiller` 记为同一个事件。它们和应用达到 PSS 或 RSS 阈值使用不同的编号。新版本在 [VpnFaultWatch](../entry/src/main/ets/vpn/VpnFaultWatch.ets) 中区分各类原因，按进程名或本会话已验证的 PID 核对归属。[事件记录](../entry/src/main/ets/vpn/VpnIncidents.ets)仅保留最近 16 条枚举、时间和有效内存数值。诊断包只导出分类，不导出系统原文和新加的内存数值。参见华为 [APP_KILLED 事件定义](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hiappevent-watcher-app-killed-events)。

在 ARM64 真机上，用户已下拉锁定最近任务。后台采样时主进程的 `oom_score_adj` 为 200，VPN 扩展为 500，主界面转到前台后主进程为 0，扩展仍为 500。未解除锁定做对照。这些数值只描述当时的进程优先级，不能单独解释某一次回收。锁定可以避免[多任务页面一键清理](https://consumer.huawei.com/cn/support/content/zh-cn00459918/)。[华为 VPN 后台说明](https://developer.huawei.com/consumer/cn/doc/harmonyos-faqs/network-kit-faq-0015)明确指出，申请长时任务后系统仍可能因资源不足终止进程。

## 与 Android v6.2.1 的对照

- [Android 设备内存分类](https://github.com/hiddify/hiddify-app/blob/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5/android/app/src/main/kotlin/com/hiddify/hiddify/utils/DeviceMemory.kt)使用系统低内存设备标记或物理内存低于 2560 MiB 的判断。鸿蒙读取可见的物理内存，在启动任何中继前一次性调用 [hcore.SetDeviceMemory](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/hcore/memory.go)。无法读取时不猜测设备等级。此次真机不属于小内存设备。
- 两端默认关闭「核心内存限制」。开启时按物理内存的 3/16 给 Go 设置软上限，鸿蒙保留已有的更小限制，无法读取内存信息时沿用 256 MiB 回退值。这个上限无法约束 ArkTS、全部系统库和文件映射。[Go GC 指南](https://go.dev/doc/gc-guide)说明了过低上限导致频繁回收的风险。
- [Android 后台服务](https://github.com/hiddify/hiddify-app/blob/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5/android/app/src/main/kotlin/com/hiddify/hiddify/bg/BoxService.kt)响应 Doze。[核心暂停逻辑](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/hcore/device_pause.go)先关闭空闲连接，再通知暂停。鸿蒙在系统内存压力下复用关闭空闲连接的接口，保持网络工作。正常回桌面不视为设备休眠，也不主动重置网络。
- [鸿蒙压力处理](../entry/src/main/ets/vpn/VpnMemory.ets)在扩展进程单独订阅环境事件，退出时注销。只处理低内存、危急及其后台级别。Go 在异步工作线程上调用 `debug.FreeOSMemory()`。危急时另通过 [appMemoryOptimizer](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-app-ability-appmemoryoptimizer)申请释放 `libhdygo.so` 的文件页。再次执行相关代码会重新载入页面。

## 代码复核

### 首包计时器

[锁定版本的观察器](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/route/h_dial_observer.go#L93-L99)在首次写入后启动 6 秒计时器。原始逻辑如下。

```go
func (w *hAnswerWatch) wrote(n int64) {
    if n > 0 && !w.sent.Load() {
        if !w.sent.Swap(true) {
            time.AfterFunc(hAnswerWait, w.stillSilent)
        }
    }
}
```

短时对象滞留，严重程度中，置信度 10/10。即使马上收到应答，定时器仍保留连接上下文。[构建补丁](../tools/Core-Overlay.ps1)在应答和下载结束时取消定时器，并处理启动与终止并发的情况。保留无回包超时和迟到应答语义。用 4096 个观察器模拟收发首包和关闭，不建立真实网络连接。经过两次 GC，额外滞留堆由约 4380 KiB 降到 4 KiB。另用[弱引用回归测试](../native/test/answerwatch/observer_test.go)核对成功、提前关闭、回包先到和并发结束四种情况。

### 桌面卡片

原版 [DesktopSession](../entry/src/main/ets/switchform/DesktopSession.ets#L195) 在自动选择时查询完整状态。下面是旧版 [状态处理](../native/go/command.go) 的主要开销。

```go
if q.Op == "status" && !c.closed && c.engine != nil {
    reply.Usage = c.engine.nodeUsage()
    reply.Invalid = invalidNodes(c.engine)
    reply.Upgrades = c.upgrades()
}
```

重复分配，严重程度中，置信度 10/10。完整状态会复制测速表及最多 1000 条已关闭连接的元数据。新命令只返回当前或最近成员、延迟和状态标志，主组和第二组均支持。Windows 对照用 8 个本地节点、200 条已关闭连接，固定历史记录，暂时关闭测试进程的自动 GC，交替测量各 20 次含 JSON 的调用。每次分配从约 200–202 KB 降到 1.36 KB。此处比较累计分配量，不能换算成常驻内存节省值。

### ArkTS 和原生桥

最终运行 `filter_on.py` 扫描 136 个文件得到 9 个候选，`filter_risk_func.py` 扫描 140 个文件得到 20 个候选。两组有重叠。复核后的结果如下。

- EntryAbility、TransferTask、VpnController 和 VpnMemory 均有注销路径。环境订阅 ID 为 0 时也会注销，延迟到达的事件不会重启隧道。NetworkWatch 在停止时注销网络对象，VpnChannel 有配套取消订阅。
- VpnOwner 和 TvTransfer 的连接回调随专用 socket 关闭，未发现同一会话反复注册的路径。NetworkEditors 的 `setIntervalText` 是编辑方法。扩展中的 `subscribe()` 也有 `unlisten` 配对。
- [原生桥](../entry/src/main/cpp/bridge.cpp)在完成路径释放 Go 字符串和异步工作项。静态检查不能排除特定协议或系统组件长期持有内存。

## 日常使用复查

日常使用中出现多次独立的扩展进程回收。系统服务记录的原因包括相机快速回收、交换空间不足及整机低内存。未见应用 PSS、RSS 或 JS 堆超限事件。有数值的退出样本约为 192–254 MiB，系统回报的 PSS 与 RSS 相同。各数值来自不同进程，不能拼成同一个 Go 堆的增长趋势。退出前缺少连续的分项数据，仍不能排除特定流量触发内存增长。

### 后续采样

扩展通过原有的分钟采样和压力回调，将数值保存在应用私有目录的 `hdy-vpn-memory-v1.bin`。最大 512 KiB，不进入诊断压缩包。以 30 秒为一组，常规和压力样本各一个 256 字节槽位，1024 组循环覆盖。槽位每 8 小时 32 分钟复用，空档可能留有更早的记录。每条为补空格的 JSON 数字数组。忽略全零、损坏或不完整的槽，按墙钟时间排序，再按进程和启动时间分段。

依次记录时间戳、PID、压力等级、系统启动后毫秒数、Go 活跃堆、堆对象大小、空闲堆、运行时未归还内存、GC 次数、协程数、RSS、匿名页、文件页、Swap、含 SwapPss 的 PSS、回收优先级、ArkTS 虚拟机对象、原生分配器占用和系统可用内存。压力样本末尾追加回收前的六个 Go 数值。内存单位为 KiB，缺失值为 -1，优先级缺失为 -1001。不同口径不可相加。应优先判断同一进程内跨多次 GC 后的活跃堆是否持续增长，再对照匿名页、文件页、原生分配器和整机可用量。

### 代码与测试复核

本次重跑 `filter_on.py` 扫描 136 个文件、命中 9 处，`filter_risk_func.py` 扫描 140 个文件、命中 22 处。新增两处为 [TransferTask](../entry/src/main/ets/notifications/TransferTask.ets) 的暂停及激活监听。它们与取消监听都按任务对象注册，释放时分别注销，旧回调不会操作新任务。新增异步文件读写在 `finally` 关闭文件，两个采样通道各自限制一个在途操作。复核未发现新的明确泄漏点。

[内存测试](../tools/Test-VpnMemory.cjs)覆盖槽位回绕、跨进程续写、权限不足、磁盘写入失败和停止时回调。[长时任务](../tools/Test-TransferTask.cjs)与[通知测试](../tools/Test-SystemActions.cjs)覆盖首次检测暂停、激活、系统取消和用户划掉。[生命周期测试](../tools/Test-VpnLifecycle.cjs)覆盖挂起后返回前台、旧状态迟到、快速连续退出和稳定运行后的再次恢复。上述测试在本机模拟运行，真机覆盖安装后由使用者自行连接观察。

## 复测

```powershell
pwsh -NoProfile -File .\native\test\Test-Loopback.ps1
pwsh -NoProfile -File .\native\test\Test-Loopback.ps1 -MemoryOnly
```

常规回环在 IPv4、IPv6 请求发出后、回复前触发内存回收，gVisor、sing15、mixed 和 system 均在同一 TCP 连接收到应答。内存专项使用本地 TLS、8 个回环节点和虚拟 TUN。每次取样前主动执行两次 GC，只用于观察保留量。

| Windows 环境 | 首次 | 最后 |
|---|---:|---:|
| 自动探测 200 轮，活跃堆 | 5500 KiB | 5801 KiB |
| 自动探测期间 goroutine | 93 | 96 |
| 第 1 与第 100 次关闭后，活跃堆 | 5426 KiB | 5522 KiB |
| 关闭后 goroutine | 52 | 52 |

为检查前 200 轮的上升趋势，另用 4 个本地节点连续探测 800 轮，每 100 轮采样。活跃堆从起始的 5456 KiB 升到第 400 轮的 5771 KiB。第 500、600、700、800 轮分别为 5800、5797、5805、5804 KiB。第 100 轮起每次采样均为 96 个 goroutine。对比堆快照，前 400 轮增加最多的采样栈来自 Go 运行时的 `runtime.malg`，第 600 到 800 轮未见明显增长。这组结果只覆盖本地样本，仍需观察日常流量下的长期变化。

ARM64 真机使用原订阅，同签名覆盖安装。原包约 7 分钟的 28 次采样中，扩展 PSS 在 100–103 MiB 之间。以下是新包一次模拟危急告警的同进程前后对照，未制造整机内存耗尽。

| 指标 | 告警前 | 告警后 |
|---|---:|---:|
| 扩展 PSS | 70004 KiB | 55779 KiB |
| 文件映射 RSS | 68364 KiB | 50036 KiB |
| Go 活跃堆 | 7078 KiB | 6841 KiB |
| Go 运行时管理的未归还内存 | 20302 KiB | 19422 KiB |
| goroutine | 72 | 72 |

测速后 PSS 回升到 66458 KiB。两次紧邻的后台低内存信号只执行一次 GC。内部采样的 level 1 和 2 分别代表低内存和危急处理路径，包含对应的后台等级。level 0 代表普通采样。不同进程的文件页驻留和共享程度会变化，不能把两个包冷启动后的差异当作代码优化收益。系统压力回调也不能保证早于系统终止送达。

保持同一次连接，回到桌面超过 10 分钟后，再次只向 VPN 扩展发送模拟危急告警。扩展 PSS 从 74136 降至 55660 KiB，文件映射 RSS 从 62560 降至 45752 KiB，Go 活跃堆从 8376 降至 7518 KiB，goroutine 保持 82 个。文件页回收占主要部分，PSS 和 RSS 统计口径不同，不能直接相减。告警后扩展 PID 未变，双栈路由仍在，隧道收发计数均持续增长。

## 空闲文件页与自然低内存通知

后续 ARM64 开发构建复用了现有隧道统计。后台首次满足空闲条件时，仅向系统申请回收核心文件页，不额外强制 GC。下表来自同一扩展的一次观察，未向设备施加内存压力。

| 触发条件 | 处理前 | 处理后 |
|---|---:|---:|
| 后台空闲，进程 RssFile | 82052 KiB | 48348 KiB |
| 系统低内存通知，Go 运行时尚未归还的内存 | 30054 KiB | 25510 KiB |
| 同一次低内存通知，Go 活跃堆 | 10219 KiB | 9977 KiB |
| 同一次低内存通知，goroutine | 95 | 92 |

两次采样间隔约十分钟，收益不能相加。文件页可重新读入，匿名页也会在系统调度下换入或换出。观测期间系统发出低内存通知，进程继续运行，不能据此推算长期回收率。长时任务的暂停、系统取消和进程回收需分别取证，详见[关键事件](proxy.md#关键事件)。

关闭对 `:disabled` 地址的冗余监测后，Windows 回环第 40 至 200 轮探测的采样点均为 83 个 goroutine。100 次启停中，第 1、20、40、60、80、100 次关闭后均为 52 个。最终关闭后的活跃堆为 5491 KiB。此结果只覆盖本地受控样本。
