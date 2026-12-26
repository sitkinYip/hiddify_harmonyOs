# Hiddify 鸿蒙移植技术方案

2026-12-26 · 首轮选型记录 · 开发环境为 Windows x64、DevEco Studio 26.0.1.450、HarmonyOS SDK 26.0.1.130（API 26）

> **目前已采用 ArkTS 和 ArkUI。** ARM64 真机已完成订阅导入、节点选择和双栈 HTTPS 代理验证，见[代理实现与实测](proxy.md)。下文保留选型时的实验和候选设计。早期本地回显见 [VPN 原型](vpn-prototype.md)。

**建议以 Hiddify v6.2.1 为首个验证基线，保留 Go Core，用 ArkTS + ArkUI 实现首版客户端。先打通一个真机 VPN 会话，再投入完整界面。** 这个选择保留了上游的配置解析、规则构建和网络引擎。原生侧负责系统授权、连接生命周期、网络变化及用户操作。包名、最低系统版本和发布渠道待定。

**Go 能运行到哪一步？** 在 HarmonyOS 7.0.0 手机模拟器里，使用社区补丁 Go 编译的 Core 已经能被原生进程动态加载并解析配置，4 个原生线程合计 20 次调用全部成功。标准 Go 对照组动态加载失败。建议用补丁组先做 ARM64 签名 HAP 验证。真机加载、引擎启动和 VPN 转发仍待验证。

## 上游基线

| 用途 | App | Core（与 App 的 Git 子模块指针一致） | Core 的 Go 要求 |
| --- | --- | --- | --- |
| 首版候选 `v6.2.1` | [51df8c8](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5) | [bb574df](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) | 1.27.3 |
| 对照 `main` 快照 | [4e1d36f](https://github.com/hiddify/hiddify-app/tree/4e1d36f0289512b61255cfdb89a610305e6753fc) | [0a0d403](https://github.com/hiddify/hiddify-core/tree/0a0d403af1491d57cfbeb03fce04c2a6f22d4728) | 1.27.5 |

本地 `upstream/hiddify-app` 和 `upstream/hiddify-core` 是两个独立的主线浅克隆，都已取回 `v6.2.1` 标签。`upstream/hiddify-core-v6.2.1` 单独检出发布版。两份 Core 都已按各自提交递归初始化子模块，App 里的 Core 子目录未重复下载。整个 `upstream/` 和实验目录 `.research/` 都被本项目忽略。

App 的 [dependencies.properties](https://github.com/hiddify/hiddify-app/blob/v6.2.1/dependencies.properties) 指定 6.2.1。发布版 [go.mod](https://github.com/hiddify/hiddify-core/blob/v6.2.1/go.mod) 用本地 `replace` 引入 [hiddify-sing-box](https://github.com/hiddify/hiddify-sing-box/tree/5a7894ca3148a27fc2eab43709dab7c6f13c63e8) 和 [ray2sing](https://github.com/hiddify/ray2sing/tree/94ced56ca6fd03a008ef057fdc79233274599fc0) 等依赖。升级时一起核对 Git 指针、构建标签及行为回归。两仓均附 GPL v3 文本，见 [App](https://github.com/hiddify/hiddify-app/blob/v6.2.1/LICENSE.md) 和 [Core](https://github.com/hiddify/hiddify-core/blob/v6.2.1/LICENSE.md)。发布前另行核对第三方依赖、分发方式与品牌使用。

## Go 核心验证

[离线探针](../tools/go-ohos-probe/offline.go) 使用真实的 `platform/ffi`、`v2/config` 和 libbox。它在 goroutine 中解析内置的单条 `direct` 配置，检查标签、调用 `FormatBytes`、触发 GC，全部成功才返回 `42`。另保留 `SetupWithPlatform`、`Start`、`Stop` 的函数地址用于链接检查。测试没有调用这三个入口、建立 VPN、读取真实订阅或启动 gRPC。

| 实验 | 实测结果 | 能得出的结论 |
| --- | --- | --- |
| Windows x64，Go 1.27.5，发布版 | `HostProbe=42` | 这份配置和检查逻辑在主机可运行 |
| 标准 Go 1.27.5 + 鸿蒙 NDK，发布版 | ARM64 和 x86_64 均生成共享库及加载器 | 两种架构的目标代码能编译、链接 |
| 同一工具链，主线 | ARM64 生成共享库及加载器 | 当前主线也能完成这一步 |
| Go 1.27.3 + 社区鸿蒙补丁，发布版 | `GOOS=openharmony`，ARM64 和 x86_64 均成功编译、链接 | 两种架构的 TLS 重定位均变为 `TLSDESC` |
| Mate 90 Pro 模拟器，API 26，x86_64，标准组 | `dlopen` 返回 `initial-exec TLS resolves to dynamic definition`，加载器退出码 3 | 该组无法在此环境中按当前方式动态加载，未进入 Go 函数 |
| 同一模拟器、同一 C 加载器，补丁组 | `ProbeCore=42`，4 个 pthread 各调用 5 次，`20/20`，退出码 0。独立复测结果相同 | 验证了原生 shell 进程的动态加载、C 到 Go 调用、配置解析和 GC |

构建使用上游 [Makefile](https://github.com/hiddify/hiddify-core/blob/v6.2.1/Makefile) 的 `CORE_TAGS`，没有覆盖可选协议、额外服务或整套发行构建。`llvm-nm` 确认三个服务函数均在库内。供 C 调用的测试导出只有 `ProbeCore`，产品桥接接口还需实现。

标准 Go 的 [支持目标](https://go.dev/doc/install/source) 和本机 `go tool dist list` 均无鸿蒙。上述标准工具链实验使用 `GOOS=linux`、`CGO_ENABLED=1`、鸿蒙 Clang 和 sysroot、`-buildmode=c-shared`。三份产物的 `DT_NEEDED` 仅列 `libc.so`，加载段对齐为 16 KiB。ARM64 仍含 `R_AARCH64_TLS_TPREL64`，x86_64 含 `R_X86_64_TPOFF64` 和 `STATIC_TLS`。这关系到运行时动态加载的线程局部存储，必须在目标系统验证。

补丁组从 [Go 1.27.3](https://github.com/golang/go/tree/2aae1000ea1d4b28923b96db28acf4e3b99d6aff) 源码和 [社区 go-patch v1.27.3](https://github.com/openharmony-command-package/go-patch/blob/v1.27.3/README.md) 独立编译，未替换主机 Go。两组的 Go 小版本和目标平台均不同，结论限于已测组合。该补丁为兼容现有依赖，仍让 `runtime.GOOS` 返回 `linux`。采用前须评估补丁维护、升级节奏和真机表现。复现命令和校验值见 [探针说明](../tools/go-ohos-probe/README.md)。

## 客户端选型

| 评估项 | 复用 Flutter | ArkTS + ArkUI |
| --- | --- | --- |
| 能直接保留的部分 | Dart 页面、状态管理、国际化、部分持久化和测试 | Go 核心、设置键、配置格式、用例和交互语义 |
| 首次启动 | 需要兼容 SDK、插件、数据库原生库及鸿蒙宿主 | 本机已有可构建的 API 26 空工程验证，仍需实现存储与页面 |
| VPN | 增加鸿蒙平台分派、平台通道、原生扩展和进程恢复 | ArkTS 原生扩展和进程恢复，首版可直接用系统 API |
| 长期成本 | 容易跟进上游页面，持续维护 Flutter 分支和插件组合 | 单独维护交互及模型兼容性，可独立适配折叠屏、平板和窗口 |

**目前 Flutter 的主要成本在启动链。** [pubspec.yaml](https://github.com/hiddify/hiddify-app/blob/v6.2.1/pubspec.yaml#L4-L11) 要求 Flutter `^3.50.3`，[锁文件](https://github.com/hiddify/hiddify-app/blob/v6.2.1/pubspec.lock#L2062-L2063) 还要求 Dart `>=3.14.0 <3.15.0-z`。本机 Flutter 为 3.47.6。核对 [CPF-Flutter 标签](https://gitcode.com/CPF-Flutter/flutter_flutter/tags) 时，稳定版为 3.44.9，3.50.0 仍是预览版。两组 App 快照的依赖文件相同。

按锁文件的 `direct main` 统计，78 项中有 73 项来自 hosted 源。按这些版本的包元数据查到 19 个 Flutter 插件，均未直接声明 `ohos`。其中 13 个能在 [CPF 适配表](https://gitcode.com/CPF-Flutter/docs/blob/main/ThirdpartyLibrarites.md) 查到同名项目，仍需分别核对版本和能力。典型问题是 [冷启动数据库](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/db/db.dart#L38-L43) 用到的 `sqlite3` 锁定为 3.9.2，而 [CPF 适配分支](https://gitcode.com/CPF-Flutter/fluttertpc_sqlite3.dart/blob/br_3.41_dev/pubspec.yaml) 为 3.6.0。尚未实际构建鸿蒙 Flutter HAP。

上游 [平台分派](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/hiddifycore/core_interface/core_interface_wrapper.dart#L9-L15) 仅把 Android 和 iOS 交给移动端实现，其他未匹配平台进入桌面实现。复用页面仍需改造 [MethodChannel、EventChannel 和前后台核心连接](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/hiddifycore/core_interface/core_interface_mobile.dart)。如果鸿蒙 Flutter 满足 SDK 约束，且能用接近原版的依赖完成冷启动、数据库迁移、扫码导入、服务重连，再用同一核心桥接层评估复用收益。

## 进程和接口

```text
UIAbility 进程                            VpnExtensionAbility 进程
ArkUI 页面、配置列表、状态展示              ArkTS 授权后的会话管理、网络监听
         │       配置 ID、版本、会话 ID           │
         ├─────────────────────────────────────►│
         ◄────── 状态快照、流量、脱敏错误 ────────┤
                                                │ Node-API
                                          C++ 工作线程与回调
                                                │ C ABI
                                          Go 桥 → Hiddify Core
                                                │
                                          libbox → sing-tun
```

1. **UI 与扩展**。参照华为[办公 VPN 示例](https://developer.huawei.com/consumer/cn/doc/architecture-guides/officenetwork-0000002795541942)，在 Stage 模型中声明 `type: "vpn"` 的扩展。按实际使用声明 `INTERNET`、`GET_NETWORK_INFO`。UI 发起 `startVpnExtensionAbility` 并处理系统授权。配置快照先原子写入应用私有目录，扩展按版本读取，参考[扩展沙箱说明](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/extensionability-overview)。只在应用内传递会话 ID 和脱敏状态，禁止在 Want、公共事件和日志中放节点或密钥。
2. **前后台职责**。保留 [App 的核心协议](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/core-link.md)。未连接时，前台先用无副作用的解析接口校验本地配置。后台扩展独占会话，在同一进程内创建 `VpnConnection`、持有 TUN、运行 Go 和处理出站 socket。不要跨进程传递普通 fd 数值。第一阶段只做本地配置，远程订阅更新和在线热切换单独验证。
3. **Go 封装**。[现有绑定](https://github.com/hiddify/hiddify-core/blob/v6.2.1/platform/ffi/ffi.json) 面向 Android 和 Apple。新增小型 Go `main` 包，封装 [ffi](https://github.com/hiddify/hiddify-core/blob/v6.2.1/platform/ffi/core.go) 和 [PlatformInterface](https://github.com/hiddify/hiddify-core/blob/v6.2.1/platform/ffi/platform.go)。第一版只开放离线校验、初始化、启停、取消启动和状态查询。跨 ABI 传长度明确的字节、整数句柄和错误码，成对释放内存。每进程只装载一份 Go 运行时，停止连接时释放会话，不反复卸载库。
4. **线程和回调**。`ffi.Start` 经 [包级 StartService](https://github.com/hiddify/hiddify-core/blob/v6.2.1/v2/hcore/start.go#L24-L65) 等待结果。用工作线程调用，Go 的同步 `OpenTun` 和 `AutoDetectInterfaceControl` 通过 C++ 与 [Node-API 线程安全函数](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/napi-data-types-interfaces) 请求 ArkTS。仅工作线程有界等待 Promise，ArkTS 线程持续处理回调。取消或超时后隔离旧会话，防止迟到回调作用于已复用的 fd。
5. **启动与恢复**。先试 [SetupMode_OLD](https://github.com/hiddify/hiddify-core/blob/v6.2.1/v2/hcore/grpc_server.go#L141-L156) 的进程内调用，验证状态、错误和停止通知完整性。`Setup` 涉及进程级工作目录、日志和全局状态，使用应用私有绝对路径并关闭调试。确需保留 gRPC 时，限定回环地址并沿用上游双向认证。UI 重进先查询当前会话，按会话 ID 关联事件，避免重复启动。启动请求返回时显示“连接中”，核心就绪且隧道检查通过再显示“已连接”。

## 真机验证顺序

[华为 Network Kit 概述](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-mgmt-overview) 明确模拟器不支持 VPN。首次验证使用签名 HAP 和 ARM64 手机。系统接口以 [VpnExtensionAbility](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-vpnextensionability/) 和 [vpnExtension](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-vpnextension/) 为准。API 11 已有基本 VPN 接口，整款应用的最低版本还要根据实际依赖及真机覆盖决定。

| 顺序 | 实验与通过条件 | 失败时怎么定位 |
| --- | --- | --- |
| 1. 动态加载 | HAP 内由 Node-API 调用 `ProbeCore`，多线程重复返回 42，退出和重进正常 | 对照标准 Go 和补丁 Go，分辨签名、加载路径、TLS、信号、回调问题。独立加载器通过后仍需测 HAP |
| 2. 系统隧道 | 单独验证授权、拒绝、`create`、`protect`、`destroy`、撤销和重试。用受控端点确认收发 | 先隔离系统权限及路由配置，再接入上游核心 |
| 3. Core 接管 | 先接一份本地配置，默认 `sing15` 成功读写 TUN，TCP、UDP、DNS、IPv4/IPv6 按预期工作 | 分开记录网卡名、标志位、fd 副本、网络监听、DNS 选网和 socket 保护 |
| 4. 生命周期 | 覆盖断网、Wi-Fi 与蜂窝切换、熄屏、清任务、系统撤销、UI 重启、启动中取消。连续 20 次启停无持续 fd 增长或残留路由 | 对照[连接 VPN 指南](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-vpnextension/)与 API 26 示例，逐版本记录 UI 退出对扩展的影响 |
| 5. 最小客户端 | 导入本地配置、选择节点、连接与停止、流量和可恢复错误。随后做订阅更新、扫码、设置与日志 | 参考上游 [配置模型](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/profiles.md)、[设置键](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/settings.md) 和 [连接恢复测试](https://github.com/hiddify/hiddify-app/blob/v6.2.1/test/features/connection/model/startup_connection_test.dart) |

### 最容易阻塞接入的三处

- **TUN 文件描述符**。把 Go 请求的地址、路由、DNS、MTU 映射到 `VpnConfig`。`create` 返回的原始 fd 由扩展管理。[libbox](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/experimental/libbox/service.go#L57-L85) 会取网卡名并自行 `dup`。桥层避免多复制一次，实测 `destroy` 对原始 fd 的关闭语义和构造失败后的回收。检查 [sing-tun 的 Linux 分支](https://github.com/hiddify/sing-tun/blob/1a08cf97216caea2d0250b77349354f0705ccae7/tun_linux.go) 使用的 `TUNGETIFF`、`O_NONBLOCK`、`F_DUPFD_CLOEXEC` 以及 [epoll 与 eventfd](https://github.com/hiddify/sing-tun/blob/1a08cf97216caea2d0250b77349354f0705ccae7/stack_go_poller_linux.go)。若系统 fd 不支持部分 ioctl，优先把平台提供的网卡名和能力接入该分支。
- **避免流量回到自身隧道**。[拨号器](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/common/dialer/default.go) 的保护钩子有条件。对 TCP 连接、UDP 首包、重连和 DNS 分别确认 `protect(socketFd)` 已成功，失败时终止该次拨号。API 22+ 可对照进程级 `protectProcessNet` 的覆盖范围。实现默认接口监听和 `GetInterfaces`，结合 [getDefaultNet](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-connection) 和 [OH_NetConn_GetAddrInfo](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/capi-net-connection-h) 区分服务器域名的初始解析与隧道内用户 DNS。
- **Linux 专用逻辑**。上游 [tun_options.go](https://github.com/hiddify/hiddify-core/blob/v6.2.1/v2/config/tun_options.go#L130-L174) 对无 `auto_redirect` 的普通 Linux TUN 可能忽略排除路由。显式识别鸿蒙平台，避免依赖桌面路由、nftables、系统代理、特权服务和可写系统目录。无法兑现的功能应禁用并告知用户。

通过前三项后再扩展 UI。若 Go 运行时稳定而 Hiddify 封装受阻，可用同一锁定版本的 libbox 单独验证平台桥，定位差异后再接回 Hiddify 的解析和设置逻辑。只有在运行时和隧道问题被定位后，才考虑扩大对上游的修改范围。
