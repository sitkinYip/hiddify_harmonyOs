# Hiddify for HarmonyOS

这是一款面向HarmonyOS终端设备的第三方代理客户端，移植自 [Hiddify App v6.2.1](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5)。你可以导入订阅、测试节点速度，按应用或网站选择走代理还是直连。

上游应用使用 Flutter，鸿蒙版用 ArkTS 和 ArkUI 重写了界面。订阅解析和流量转发仍由 [Hiddify Core v6.2.1](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) 负责。连接时，这个 Go 核心运行在 HarmonyOS 的 VPN 扩展中。

当前为 [v0.1.2 预发布版](https://github.com/sitkinYip/hiddify_harmonyOs/releases/tag/v0.1.2)，最低要求 **HarmonyOS API 26**。可[下载 ARM64 手机包（未签名，38.6 MB）](https://github.com/sitkinYip/hiddify_harmonyOs/releases/download/v0.1.2/Hiddify-HarmonyOS-v0.1.2-arm64-v8a-unsigned.hap)，按[自签名安装教程](docs/installation.md)装到手机，也可以[从源码构建](#从源码构建)。应用在桌面上显示为「Hiddify」。

<p align="center">
  <img src="docs/images/home.jpeg" width="30%" alt="首页，显示当前订阅、连接按钮和所选节点">
  <img src="docs/images/nodes.jpeg" width="30%" alt="节点列表，可搜索、测速或切换到自动选择">
  <img src="docs/images/apps-demo.jpeg" width="30%" alt="分应用路由，勾选需要走代理的应用">
</p>

<p align="center">首页、节点列表和分应用路由。截图来自模拟器，使用虚构配置。</p>

## 第一次连接

本项目不提供代理服务器。请先准备可信的订阅链接、二维码或节点配置。

连接后，手机的 IPv4 和 IPv6 默认路由会指向 VPN。初始设置对所有应用生效。若只想让浏览器走代理，连接前在「设置 → 路由 → 分应用路由」选「仅代理」，勾选浏览器并保存。列表里找不到应用时，可以[按包名添加或同步手机清单](docs/proxy.md#应用清单)。

「仅代理」和「绕过」分别记住勾选的应用。需要让不同网站走不同节点时，可在[路由规则](docs/advanced-routing.md#匹配顺序)中筛选节点并单独选择。连接异常时，可在[设置 → 日志](docs/proxy.md#日志与诊断)筛选来源或导出本地诊断包。

1. 点首页右上角的「＋」，粘贴订阅链接、扫描二维码或选择配置文件。也可以选「手动 → 新建节点」。核对预览后点「添加」。
2. 新订阅有多个节点时，应用默认按延迟自动选择。要手动选择，点首页底部的节点栏。
3. 点首页中央的连接按钮，在系统弹窗中确认 VPN 授权。应用会[检查 HTTPS 响应是否经隧道返回](docs/proxy.md#如何判定连通)，通过后才显示「已连接」。

同一份订阅内可以直接切换节点。切换订阅会触发重连，默认设置下可能短暂断网或直连。可在「设置 → [断网保护](docs/proxy.md#断网保护)」开启保护，让已经进入 VPN 的流量在重连失败时保持阻断。开启后默认长按连接按钮 1.5 秒断开。返回桌面保留连接，从最近任务划掉应用会断开并解除保护。

## 功能与兼容性

- 在[订阅管理](docs/proxy.md#订阅管理)中批量更新订阅，按名称、协议或地区筛选节点。导入和刷新时可查看可用、跳过和筛除的节点数。应用在前台时会检查哪些订阅需要更新，更新失败时保留原配置。
- 节点页可以测延迟和带宽。[自动选择](docs/proxy.md#节点自动选择与切换)有 8 种策略，包括保持稳定、首个可用和负载均衡。在「设置 → 自动选择」可以限定地区，或让应用优先保留当前出口地区。
- 已连接时，在首页点[连接健康](docs/proxy.md#连接健康和活动连接)查看各跳状态，点国旗检查实际出口或服务可用性。右上角的「活动连接」可查每条连接的应用、规则、流量和实际节点。
- 在「活动连接」输入目标可[试算路由](docs/proxy.md#路由试算与泄漏检查)。首页盾牌提供泄漏检查，断开后可以检查当前网络。
- 在节点列表设置 [Keep Top](docs/proxy.md#keep-top)。可按订阅保留最快的几个节点、手选节点，或让休眠节点重新参加测速。
- [分流与 DNS](docs/advanced-routing.md)支持地区和鸿蒙系统服务直连、广告与恶意地址拦截、Fake DNS 及路由前解析。新安装默认仅使用 IPv4，双栈用户可选优先 IPv4 或 IPv6。升级保留已有设置。
- 开发调试包可在单条规则中按[来源应用](docs/owner-routing.md)拦截或指定代理。首次使用须在电脑上同步所选应用的本机 UID，24 小时后或应用重装后需重新同步。
- 「设置 → 入站」默认使用 gVisor。[实验网络栈和网段排除](docs/network-stacks.md)提供替代选项，排除网段会绕过 VPN。
- 使用[链式代理](docs/proxy.md#链式代理与-tls)时，可选固定节点或用另一份订阅作为前置或落地代理。点节点页标题旁的下拉按钮可切换节点组。WARP 和 Psiphon 也可作为额外一跳，已用受控服务验证配置和双跳流程。
- 在[入站和共享设置](docs/proxy.md#服务商共享与设置迁移)中，可单独运行本机 HTTP / SOCKS5 代理，或在 VPN 模式下同时开启本机端口。局域网共享默认关闭。
- 从「设置 → ⋯」导入或导出 JSON。完整设置可能含凭据。长按图标可连接、断开或切换，也可以添加桌面服务卡片。

可导入的节点类型包括 VLESS、VMess、Trojan、Shadowsocks、Hysteria 1/2、TUIC、AnyTLS、Snell、SOCKS 和 HTTP。客户端会跳过不支持的节点，订阅中的自定义路由和嵌套代理链也不会自动导入。

在 ARM64 真机上，IPv4 和 IPv6 的 HTTPS 响应都经 VPN 隧道返回。真机测试还覆盖了在线切换节点、固定双跳，以及 Wi-Fi 和蜂窝网络之间的切换。公网测试尚未覆盖所有协议，x86_64 模拟器只做了离线测试。详见[实测记录](docs/proxy.md#验证记录)和 [Android 版功能对照](docs/android-parity.md)。

## 从源码构建

构建脚本适用于 Windows x64 和 PowerShell 7。首次构建前，请按[开发环境说明](docs/development.md#准备构建环境)安装 DevEco 工具链，下载 Hiddify Core 及其子模块，编译带 OpenHarmony 补丁的 Go 1.27.3。无需安装 Flutter SDK。

在仓库根目录运行以下命令，生成 ARM64 和 x86_64 两套核心库并安装依赖。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1 -Check
pwsh -NoProfile -File .\tools\Build-Core.ps1
ohpm.bat install --all
```

首次构建时，`Build-Core.ps1` 会从[无签名模板](build-profile.template.json5)创建 `build-profile.json5`，已有配置会保留。用 DevEco Studio 打开仓库根目录，为目标手机配置调试签名，然后在同一终端打包。

```powershell
devecocli.cmd build
```

签名包位于 `entry/build/default/outputs/default/entry-default-signed.hap`。

### 安装到手机

解锁手机并允许 USB 调试。如果 Hiddify 已连接，请先断开。运行 `hdc list targets`，将下面的 `设备标识` 替换成目标手机对应的值。

```powershell
.\Install.cmd -Device "设备标识" -SkipBuild -SkipCatalog
```

脚本会覆盖安装刚构建的调试包并启动应用，保留已有配置，不会自动连接 VPN。去掉 `-SkipCatalog` 会从手机读取[应用清单](docs/proxy.md#应用清单)，供分应用路由使用。其他参数见[安装脚本说明](docs/development.md#安装选项)。

## 参与开发

[移植方案](docs/harmonyos-port.md)记录了选用 ArkUI 和移植 Go 核心的过程。[开发指南](docs/development.md)列出了源码入口和调试工具。提交修改前可以先跑[本地回归测试](docs/proxy.md#本地回归)。

[反馈问题](https://github.com/sitkinYip/hiddify_harmonyOs/issues)时，请附上系统和应用版本、复现步骤、预期结果及实际表现。涉及导入失败时，可用虚构节点提供最小配置。请勿上传真实订阅链接、二维码、节点凭据、签名文件或原始设备日志。

## 开源协议与致谢

Hiddify for HarmonyOS 采用 [GNU 通用公共许可证第 3 版](LICENSE)（`GPL-3.0-only`），与上游 [Hiddify App](https://github.com/hiddify/hiddify-app/commit/277c5b2cfea9a1fbba4e97c4a6e18b402f2b57f2) 和 [Hiddify Core](https://github.com/hiddify/hiddify-core/commit/623cd994b2484e200bd496c21c658b4fce3ac981) 一致。

本项目允许商用。仅供自己使用的修改无需公开。对外分发修改版时，须保留版权声明，附上许可证，标明改动和日期，并按 GPL v3 授权整个修改版。

发布 HAP 时，须按许可证第 6 条向接收者提供对应版本的完整源码。可以在安装包下载链接旁附上源码链接，包含构建脚本、所用版本的核心及其依赖。

感谢 Hiddify 和 [sing-box](https://github.com/SagerNet/sing-box) 的开发者。第三方代码和素材保留各自的版权与许可声明。

- 应用图标、标志和首页地图来自 [Hiddify App v6.2.1](https://github.com/hiddify/hiddify-app/blob/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5/LICENSE.md)。
- [Hiddify Core](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/LICENSE.md) 使用 hiddify-sing-box，鸿蒙版的[协议字段表](entry/src/main/ets/profiles/ProtocolSchema.ets)也由它的配置定义生成。[该项目的许可证](docs/licenses/hiddify-sing-box.txt)另有关于名称使用和暗示关联的限制。
- [EntryAbility](entry/src/main/ets/entryability/EntryAbility.ets) 基于华为的代码修改，原代码采用 [Apache License 2.0](docs/licenses/Apache-2.0.txt)。
- [内置分流规则](docs/advanced-routing.md#内置数据)、[节点旗帜](docs/node-flags.md#素材)和[分应用图标](docs/simple-icons-notice.md)的来源与许可见各自说明。
