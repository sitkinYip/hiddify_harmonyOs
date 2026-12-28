# Windows 开发指南

[返回项目首页](../README.md) · [构建调试包](../README.md#从源码构建) · [本地回归测试](proxy.md#本地回归)

## 准备构建环境

以下步骤适用于 Windows x64。用 PowerShell 7 打开仓库根目录。首次构建需要联网下载源码和 Go 模块。

### 1. 安装开发工具

安装 Git、[DevEco Studio](https://developer.huawei.com/consumer/cn/download/) 和完整的 HarmonyOS API 26 SDK，确认 SDK 包含原生编译工具链。另装一份 [Windows 版 Go](https://go.dev/dl/)，用它来编译下一步的 OpenHarmony 工具链。Go 1.27.3 要求[引导编译器至少为 1.24.6](https://github.com/golang/go/blob/go1.27.3/src/cmd/dist/notgo124.go)。

[Use-DevEco.ps1](../tools/harmonyos-windows/scripts/Use-DevEco.ps1) 让当前 PowerShell 使用 DevEco Studio 自带的 Node、JBR、OHPM 和 HDC。关闭终端后，系统默认的 Node 和 Java 保持不变。若脚本找不到 IDE，可传入 `-StudioHome` 指定安装目录。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
```

如果还没有 [DevEco CLI](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-deveco-cli-options/)，在同一终端运行下面的安装命令。已安装时只需运行第二行检查环境。

```powershell
npm.cmd install --global --prefix "$env:LOCALAPPDATA\HarmonyOS\DevEcoCLI" '@deveco/deveco-cli@1.3.1-stable'
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1 -Check
```

项目验证过的组合为 DevEco Studio 26.0.1.450、SDK 26.0.1.130 Release、OHPM 26.0.1.220、Hvigor 6.26.22 和 HDC 3.2.0f。

### 2. 取得上游核心并编译 Go

1. 按[工具链说明](../tools/go-ohos-probe/README.md#取得基线)检出 Hiddify Core v6.2.1，递归初始化子模块。默认路径是 `upstream/hiddify-core-v6.2.1`。构建脚本会检查提交和子模块版本。
2. 在[OpenHarmony 社区工具链对照](../tools/go-ohos-probe/README.md#openharmony-社区工具链对照)中执行第一个代码块，直到 `make.bat` 完成。示例里的 `GOROOT_BOOTSTRAP` 指向本项目可选工具的安装目录。若使用 PATH 中的 Go，请把该赋值行换成 `$env:GOROOT_BOOTSTRAP = (go env GOROOT)`。编译结果应包含 `.research/go1273-src/bin/go.exe`。
3. 回到[从源码构建](../README.md#从源码构建)。无需运行探针或启动模拟器。普通 Windows Go 无法直接替代带补丁的编译器，原因见[动态加载对照](harmonyos-port.md#go-核心验证)。

[Build-Core.ps1](../tools/Build-Core.ps1) 将 `libhdygo.so` 写入 `entry/libs/arm64-v8a/` 和 `entry/libs/x86_64/`。改动 `native/go/` 后重新运行 `pwsh -NoProfile -File .\tools\Build-Core.ps1`。只改 ArkTS 可以直接执行 `devecocli.cmd build`。

### 3. 配置签名

在 DevEco Studio 的 Signing Configs 中配置目标设备的调试签名。调试包名为 `com.sitkinyip.hiddify`。脚本只在根目录缺少 `build-profile.json5` 时创建该文件。需要共享产品配置时，请同步修改[无签名模板](../build-profile.template.json5)，将证书、签名参数和生成的库留在本机。

## 手机发布包

完成上面的环境准备和核心编译后，在仓库根目录运行以下命令。只构建手机核心时可给 `Build-Core.ps1` 加 `-Target arm64`。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
ohpm.bat install --all
pwsh -NoProfile -File .\tools\Build-PhoneHap.ps1
```

脚本输出 `entry/build/default/outputs/default/entry-default-unsigned.hap` 的大小和 SHA-256。对外分发时选这份未签名文件。已经配置本机签名时，同目录下的 `entry-default-signed.hap` 仅供本机验证。用 `-VerifyOnly <HAP 路径>` 可单独复查包内架构和压缩状态。

[发布配置](../entry/build-profile.json5)用 `abiFilters` 指定 ARM64，再通过 `nativeLib.filter.excludes` 排除预编译的 x86_64 库。只设第一项仍会打进模拟器的 Go 核心。普通调试构建继续支持 ARM64 手机和 x86_64 模拟器。

GitHub 手机包使用 [Hvigor 压缩选项](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-hvigor-set-options)压缩原生库。安装时由系统解压，安装占用大于下载体积。将来上架时可按[华为包体积优化建议](https://developer.huawei.com/consumer/cn/doc/best-practices/bpta-decrease-pakage-size/)保留默认的原生库打包方式。切换构建参数后若校验失败，请先清理编译产物，再重新构建。

## 发行渠道

正常运行 `devecocli build` 或安装脚本即可。[分发逻辑](../entry/src/main/ets/settings/Distribution.ets)读取包内构建标记和[本应用签名的分发类型](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-bundlemanager-applicationinfo/)。调试和发布编译模式与发行渠道独立。

| 渠道 | 自动识别条件 | 更新和反馈 |
| --- | --- | --- |
| 社区版 | `none` 或 `developer_id`，且证书为 `debug` 或 `release` | GitHub Releases 与本仓库 Issues。自动检查默认关闭，反馈需用户手动提交。 |
| AppTest | `internaltesting` 或旧的 `crowdtesting` | 提示用户在 AppTest 查看测试版更新、提交反馈。公开测试页和专用反馈链接可另行配置。 |
| 应用市场 | `app_gallery` | 用户主动检查时通过 [AppGallery Kit](https://developer.huawei.com/consumer/cn/doc/harmonyOS-faqs/appgallery-kit-faq-0006/) 检查版本，确认存在更新后调用系统升级弹窗。尚无反馈地址，仅提供本地报告和用户主动导出。 |
| 未配置 | 其他类型或无法读取分发信息 | 保留本地报告，无更新和反馈站点。 |

需要在获得渠道签名之前调试时，在启用 DevEco 环境的 PowerShell 中单次指定渠道。命令只构建 HAP，沿用本机已有签名。邀请测试包应显式指定 `apptest`，因为它可能与正式版使用相同发布证书。测试标记和内测证书优先，之后识别应用市场。参数省略时回到 `auto`。

```powershell
hvigorw.bat --mode module -p product=default -p module=entry@default -p buildMode=debug -p hdyDistribution=apptest assembleHap
hvigorw.bat --mode module -p product=default -p module=entry@default -p buildMode=debug -p hdyDistribution=appgallery assembleHap
```

各渠道在 `Distribution.ets` 分别维护 `privacy`、`terms`、`feedback` 和可选的 `testPage`。只配置实际发布的公开地址，不把邀请凭据写进包里。缺少政策链接时，欢迎页和关于页均隐藏对应入口。华为渠道不沿用社区版的自动检查、版本缓存或 Issues 入口。源码与开源代码许可仍可主动查看。

尚未创建本项目的 AppTest 测试任务或验证应用市场线上升级。正式分发前，需在对应签名和真实任务下核对渠道、升级弹窗、反馈去向以及鸿蒙版自己的隐私和服务文件。

## 安装选项

首次构建和签名完成后，可以用 [Install.cmd](../Install.cmd) 构建并覆盖安装调试包。脚本默认会从目标手机同步应用名称和包名，启动应用后检查导入结果。它不会主动连接 VPN。只连接一台设备时也可以双击脚本。

安装前请断开本应用的 VPN，解锁手机，允许 USB 调试。用 `hdc list targets` 查看设备标识。多台设备在线时必须指定目标。

| 参数 | 用途 |
| --- | --- |
| `-Device "设备标识"` | 只操作指定手机 |
| `-SkipBuild` | 安装上次构建的签名调试包 |
| `-SkipCatalog` | 不读取手机应用清单，保留原有清单和图标 |
| `-NoIcons` | 同步应用名和包名，移除上次同步的个人图标 |
| `-NoLaunch` | 安装后不启动应用，已同步的清单留到下次启动时导入 |

仅需刷新[分应用清单](proxy.md#应用清单)时，在手机上断开 Hiddify 后执行以下命令。将 `设备标识` 换成上一步列出的目标。

```powershell
pwsh -NoProfile -File .\tools\Sync-RoutingApps.ps1 -Device "设备标识"
```

公共安装包使用[通用单色图标](simple-icons-notice.md)。[个人图标](proxy.md#个人图标)单独保存在本机，只向匹配的手机自动同步。不要把 `.routing-icons/` 中的文件复制到应用资源目录。

## 源码与测试

| 模块 | 入口 |
| --- | --- |
| ArkUI 界面 | [首页](../entry/src/main/ets/pages/Index.ets)、[公共组件](../entry/src/main/ets/components/) |
| 订阅管理 | [下载订阅](../entry/src/main/ets/profiles/Subscription.ets)、[解析节点](../native/go/subscription.go)、[本地存储](../entry/src/main/ets/profiles/ProfileStore.ets) |
| VPN 会话 | [授权与控制](../entry/src/main/ets/vpn/VpnController.ets)、[系统 VPN 扩展](../entry/src/main/ets/vpn/HiddifyVpnAbility.ets) |
| 原生接口 | [C++ Node-API 桥](../entry/src/main/cpp/bridge.cpp)、[Go 核心接入](../native/go/proxy.go)、[网卡适配](../native/go/platform.go) |

[上游基线](harmonyos-port.md#上游基线)列出了 App、Core 和依赖的提交。[从订阅到隧道](proxy.md#从订阅到隧道)说明了进程间如何传递配置、建立连接和释放网卡。早期实验见 [UDP 回显原型](vpn-prototype.md)。

[本地回归测试](proxy.md#本地回归)使用虚构配置和本机回环服务。真机测试前请确认设备和网络影响，系统 VPN 授权由使用者确认。断开后检查 VPN 扩展进程、`vpn-tun` 网卡及双栈隧道默认路由是否已清理。模拟器和真机的验证范围见[实测记录](proxy.md#验证记录)。

## 可选的开发助手

构建 HAP 无需配置 Codex、MCP 或 Flutter。需要复现项目使用的辅助工具时，准备好 Python 3.11+ 和 Codex CLI，在已信任此工作区的终端中运行以下命令。

```powershell
.\tools\Setup-Harmony.ps1
codex mcp get deveco-mcp
codex mcp get harmonyos_developer_knowledge
```

[Setup-Harmony.ps1](../tools/Setup-Harmony.ps1) 会安装 DevEco CLI、DevEco Code 及鸿蒙技能，配置本地语言服务 `deveco-mcp`，并注册用户级[鸿蒙开发者知识 MCP](https://developer.huawei.com/consumer/cn/doc/start/hosknowledgemcp-0000002664603963/)。已有 `.codex/config.toml` 会保留。移动工程后，请核对 `cwd` 和 `PROJECT_PATH` 是否指向仓库根目录。远程文档查询只传公开关键词。

需要分析上游 Flutter 和 Go 项目时，再安装 Flutter SDK 并运行 [Setup-Upstream.ps1](../tools/Setup-Upstream.ps1)。脚本可用 `-FlutterHome` 指定 SDK，配置 [Dart MCP](https://docs.flutter.dev/ai/get-started) 和 [gopls](https://go.dev/gopls/features/mcp)。分析用的 Go 位于 `%LOCALAPPDATA%\HarmonyOS\Hiddify\go`。工具已安装且缓存齐全时，两份脚本都可加 `-Offline`。更改配置后重新打开 Codex 会话。

```powershell
.\tools\Setup-Harmony.ps1 -Offline
.\tools\Setup-Upstream.ps1 -Offline
```

日常查文档或查看设备列表时，直接使用 DevEco 工具即可。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
devecocli docs search VpnExtensionAbility --limit 3
devecocli emulator list
hdc list targets
```

### 技能来源

- [HarmonyOS Agent Skills](https://gitcode.com/HarmonyOS_Skills/harmonyos-agent-skills) 使用 `release` 分支的发布包，按[清单](../tools/harmony-skills.lock.json)校验 SHA-256，附 [MIT 许可证](../tools/HarmonyOS-Skills.LICENSE)。8 个基础技能安装在用户目录，45 个安装在工程中。其余 18 个为可选项，已缓存时可用 `python .\tools\restore-skills.py --offline --all` 恢复。缓存目录为 `%LOCALAPPDATA%\HarmonyOS\SkillArchives`。
- 项目还提供 [Windows 工具说明](../tools/harmonyos-windows/SKILL.md)和 [Hiddify 界面规范](../.agents/skills/hiddify-ui/SKILL.md)。上游分析脚本另装 5 个 [Flutter 和 Dart 技能](https://github.com/flutter/agent-plugins/tree/4525385100af3536abbe04230bcf2fea265ae56d/skills)。
- [社区技能安装脚本](../tools/install-community-skills.py)按固定版本补齐用户目录中的 20 个技能，涵盖代码评审、文档、构建和界面设计。运行 `python .\tools\install-community-skills.py --check` 只检查本机文件。鸿蒙页面以 ArkUI 和设备验证为准。
- [pstack](https://github.com/cursor/plugins/tree/3f7f415a493a0d5d42c8a178469f0146e8e7f6a1/pstack) 由[独立脚本](../tools/install-pstack.py)安装，含 60 个技能和 22 个流程。用 `$poteto-help` 查看用法，`$poteto-mode` 选择流程，`$unslop` 精简文案。重名入口为 `$pstack-tdd` 和 `$pstack-teach`。运行 `python .\tools\install-pstack.py --check` 检查安装结果。
