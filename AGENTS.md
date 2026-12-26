# Hiddify 的 HarmonyOS 移植

仓库根目录是 API 26 Stage 工程，调试包名 `com.sitkinyip.hiddify`。先读 [代理实现与实测](docs/proxy.md) 和 [工具链说明](tools/go-ohos-probe/README.md)。用原生 ArkUI 开发界面。改动 `native/go` 后执行 `pwsh -NoProfile -File .\tools\Build-Core.ps1` 重建双架构核心。`upstream/`、`.research/`、`entry/libs/` 和本机签名配置 `/build-profile.json5` 不进 Git，产品配置改动应同步到无签名模板。真机操作要明确目标设备，只测试本应用。系统 VPN 授权由用户确认。当前连接会设置双栈默认路由。真机测试前告知影响，测试结束核实网卡和路由已清理。

## 开发依据

- 先读 [README](README.md) 的工具说明。在 Windows 上执行 `& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1 -Check` 可以给当前进程切换到 DevEco 的 Node 和 JBR。普通终端默认使用独立的 Node 和 JDK。
- 核实 API 时结合华为 `harmonyos_developer_knowledge`、`devecocli docs search`、实际工程 SDK 的声明文件和最小编译验证。通用指引见 [harmonyos-windows](tools/harmonyos-windows/SKILL.md)。用 `deveco-mcp` 前先检查工程根与 `PROJECT_PATH` 一致，第一次同步可能需要等待。
- 原版技能在 `~/.agents/skills` 和本项目 `.agents/skills`，按任务选用。部分旧版技能提到的 CodeGenie 或 DevEco 专用工具名在 Codex 中不可用。语法诊断改用 `deveco-mcp.check`，打包用 `devecocli build`，设备操作查 `devecocli device --help`。

## 界面和组件

- 分应用图标只在公共资源中维护通用单色标识。个人图标、手机清单和绑定信息留在本机，禁止将 `.routing-icons/` 下的素材复制到工程资源目录或加入 Git。调试机需要彩色图标时通过 [个人图标同步](docs/proxy.md#个人图标) 处理。

- 写界面、组件或中文文案时，先用 [hiddify-ui](.agents/skills/hiddify-ui/SKILL.md)。标题默认独立显示。删掉复述控件的副标题、口号和凑版面的说明。保留会改变用户决定的状态、权限理由、操作后果和恢复办法。
- 原生交互遵循目标平台。需要精简页面时参考 `impeccable` 的 `distill`、`clarify`、`quieter`，需要细查按钮和反馈时用 `ux-writing`。网站和 React 技能只用于对应技术栈，不把营销页结构或 CSS 规则套到鸿蒙页面。
- 评审先看实际改动、失败路径和测试证据。尚无提交基线时，用 `code-review-and-quality` 检查工作区，包括准备提交的新文件。组件接口可用 `api-and-interface-design`，边界数据可用 `break-ui`，有真实提交范围再用 `code-review` 对照需求与规范。

## 移植时需要验证的边界

- 分别记录 [hiddify-app](https://github.com/hiddify/hiddify-app) 和 [hiddify-core](https://github.com/hiddify/hiddify-core) 的目标 commit、依赖与各自许可证。上游 Flutter 界面和 Go 核心独立验证。不要把桌面支持或 Android 的构建结果当成鸿蒙兼容性证明。
- 第三方 VPN 先查 [连接 VPN](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-vpnextension/)、[VpnExtensionAbility](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-vpnextensionability/) 和 [vpnExtension](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-vpnextension/)。本机 `@kit.NetworkKit` 导出 `VpnExtensionAbility` 与 `vpnExtension`。核对 Stage 模型、系统授权、扩展生命周期、虚拟网卡文件描述符归属、`protect(socketFd)` 的调用时机、断线回收及网络切换。区分模拟器和真机结论。
- 评估原生桥接时核实 ABI、动态库依赖、线程回调与资源释放。用 `hmos-arkts-napi-side-effect-fixer`、`hmos-cppcrash-analysis`、`hmos-fdleak-analysis` 等技能定位具体问题。NDK 能编译 C++ 不能说明 Go 网络核心已适配。
- 使用脱敏测试配置。私钥、签名材料、订阅 URL、真实节点、设备日志和令牌不进 Git，也不作为远程文档查询参数。提交前检查 `git status`。
