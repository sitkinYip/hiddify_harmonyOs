# 本地 VPN 原型（历史记录）

> 这是早期仅限本应用的 UDP 回显实验。现有客户端已接入远程节点和双栈默认路由，请按[代理实现与实测](proxy.md)操作。下文中的页面、路由及测试步骤仅描述当时的实现。

当前版本为 `0.1.0`，包名 `com.sitkinyip.hiddify`，目标与最低版本暂定 HarmonyOS API 26。原生界面只有一个连接页。登录、远程订阅和出口节点不在这次验证范围内。

## 在手机上复测

1. 打开「Hiddify 测试」。等「Go 核心」显示「自检通过」。这一步不申请系统 VPN 权限。
2. 如果手机正在使用其他 VPN，先确认是否方便切换。点「连接」，首次使用时在系统对话框中授权。
3. 同时看到「已连接」和「已收到 UDP 回包」才算通过。仅有系统 VPN 图标不能证明测试成功。
4. 点「断开」。确认页面回到「未连接」，再连接时会使用新的随机测试内容。

本次只给本应用配置 `198.18.0.2/32` 路由。系统仍会按 VPN 应用处理授权，未配置任何默认路由或远端服务器。测试结束应断开连接。

## 从按钮到回包

| 环节 | 实现 |
| --- | --- |
| 界面 | [Index.ets](../entry/src/main/ets/pages/Index.ets) 使用原生 ArkUI 的 Button、SymbolGlyph、LoadingProgress、Scroll、Row 和 Column。浅色与深色资源分开定义 |
| 会话控制 | [VpnController](../entry/src/main/ets/vpn/VpnController.ets) 发起系统授权，按会话 ID 处理取消、超时、断开和重进。[VpnChannel](../entry/src/main/ets/vpn/VpnChannel.ets) 按应用包限定事件发布和接收 |
| 系统 VPN | [HiddifyVpnAbility](../entry/src/main/ets/vpn/HiddifyVpnAbility.ets) 在 VPN 扩展进程创建 `VpnConnection`，调用 `protectProcessNet`，再创建 `198.18.0.1/30`、MTU 1500 的 TUN。只有收到发起方确认后才创建网卡 |
| 原生桥 | [bridge.cpp](../entry/src/main/cpp/bridge.cpp) 通过 Node-API 工作队列调用 `HdyCheck`、`HdyStart` 和 `HdyStop`。Go 运行时在进程内只加载一次。排队前复制 fd，任务结束释放临时副本。原始 fd 始终留在扩展内 |
| 配置和引擎 | [engine.go](../native/go/engine.go) 使用 [Hiddify ReadSingOptions](https://github.com/hiddify/hiddify-core/blob/v6.2.1/v2/config/config.go) 和 libbox 注册表，直接创建并启动锁定版本的 sing-box。当前绕开上层管理服务，未接入完整的 hcore 设置、订阅或 gRPC |
| 收发 | [platform.go](../native/go/platform.go) 复制系统 fd，通过非阻塞读写、poll 和 gVisor channel 接收 IPv4 包，避开桌面网卡探测。关闭时唤醒读循环并回收副本。只允许 [echo.go](../native/go/echo.go) 的进程内回显，其他目标丢弃 |
| 验证 | 原 `EchoProbe.ets` 在 UI 进程绑定 TUN 地址，向 `198.18.0.2:39091` 发出随机 UUID，逐字节核对回包和来源地址、端口。失败时停止本次会话 |

应用内 [HdyCheck](../native/go/check.go) 使用一对输入、输出管道代替系统网卡。它构造 IPv4 UDP 包并验证返回的地址、端口、校验和和内容。这个测试和真实会话共用解析器、协议栈和回显实现。早期 [工具链探针](../tools/go-ohos-probe/README.md) 只检查配置解析和 ABI，两者用途不同。

## 2026-12-26 验证记录

| 环境 | 实际结果 |
| --- | --- |
| Windows x64，DevEco Studio 26.0.1.450 | 已签名调试 HAP 构建成功，已核验包含两种 ABI 的 `libhdygo.so`、`libhiddify.so` 和 `libc++_shared.so` |
| Mate 90 Pro 模拟器，API 26，x86_64 | 应用成功启动，ArkUI 显示自检通过。[C 回归测试](../native/test/engine.c) 完成 20 轮模拟收发、重复启动拒绝和重复停止。扫描 fd 0–255，前后均为 11 个 |
| SGT-AL10 手机，API 26，ARM64 | 签名安装和应用内自检成功。系统授权后连续 3 次 `Core start=0`，每轮 ArkUI 均确认收到 UDP 回包，3 次 `Core stop=0`。最终页面未连接，VPN 进程已退出 |

首轮授权等待超过 60 秒，曾出现长时间等待停止的情况。现在授权等待时间为 180 秒，系统停止请求有 5 秒上限。已复测授权后的正常连断，未再次计时复现长时间授权。模拟器不承担系统 VPN 验证，参考[华为 Network Kit 文档](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-mgmt-overview)。

## 构建和调试

构建命令见 [README](../README.md)。新工作区的根配置由 [Build-Core.ps1](../tools/Build-Core.ps1) 从模板创建，保留已有签名。需要在其他机器重签时，使用 DevEco Studio 的 Signing Configs 或在华为开发者 CLI 登录后申请调试签名。签名材料、构建产物和设备日志都留在本地。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
hdc.exe list targets
# 仅在确认的调试设备上执行以下命令
$device = Read-Host 'HDC target'
hdc.exe -t $device install -r .\entry\build\default\outputs\default\entry-default-signed.hap
hdc.exe -t $device shell aa start -a EntryAbility -b com.sitkinyip.hiddify
hdc.exe -t $device shell hilog -x -T Hiddify
```

日志中 `Core self-test=42` 表示离线自检通过。`VPN state` 的 0、1、2、3、4 分别表示空闲、启动中、收到有效回包、停止中、失败。设备锁屏时先解锁。若核心自检失败，检查 HAP 内两种架构的库、动态 TLS 和 Go 返回码，勿直接放开路由范围。

启动图标来自 [Hiddify App v6.2.1](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/ic_launcher-playstore.png)，保留上游原图。代码和资源来源见上游 [App 许可证](https://github.com/hiddify/hiddify-app/blob/v6.2.1/LICENSE.md)及 [Core 许可证](https://github.com/hiddify/hiddify-core/blob/v6.2.1/LICENSE.md)。本次仅做本地调试。
