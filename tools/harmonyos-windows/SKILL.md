---
name: harmonyos-windows
description: Windows 上开发鸿蒙原生应用、排查 DevEco Studio、HarmonyOS SDK/NDK、ArkTS、ArkUI、OHPM、Hvigor 或 HDC 环境问题时使用。定位工具链、核实 API 版本并连接华为官方文档和本地语言服务。
---

# Windows 鸿蒙开发

这是本地工作指引。华为原版开发技能和文档是独立来源。

## 定位工程与 SDK

- 先找 `build-profile.json5`、`oh-package.json5`、`AppScope/app.json5` 和各模块的 `module.json5`。在实际工程根运行命令，检查 product、模块、target/compatible SDK、设备类型和签名配置。不要从机器上安装的最高 API 推断最低支持版本。
- 当前进程找不到工具或 Node/Java 版本不兼容时，执行 `& "$HOME\.agents\skills\harmonyos-windows\scripts\Use-DevEco.ps1" -Check`。脚本设置当前 PowerShell 进程的环境变量，优先使用 IDE 内置运行时。可用 `-StudioHome` 指定安装根。`DEVECO_SDK_HOME` 指向 `sdk`，`OHOS_NDK_HOME` 指向 `sdk\default\openharmony\native`。
- 在声明所用 SDK 中查 `openharmony\ets\kits`、`openharmony\ets\api`、`hms\ets` 及 `native\sysroot\usr\include`。检查导出名、`@since`、系统能力、权限、模型和废弃注解。OpenHarmony 的样例需在目标 HarmonyOS SDK 再验证。

## 找到可验证的答案

1. 查 Kit 开发方案时用 `hmos-one-sdk-skill`，语言约束和界面问题分别用 `hmos-arkts-knowledge-retriever`、`hmos-arkui-knowledge-retriever`。保留包内的子技能目录。
2. 查最新指南时用 `harmonyos_developer_knowledge`。先用 `searchDocuments` 传 `{"SearchDocumentsReq":{"query":"Kit 名和 API 名","topK":5}}`，再用 `getDocumentsById` 传 `{"GetDocumentsByIdRequest":{"names":["原样的 parent 值"]}}`，一次最多 10 篇。只发送公开的技术关键词，避免将用户数据和项目源码作为查询。引用文档标题、链接和适用版本。
3. 离线或未加载 MCP 时用 `devecocli docs search <关键词> --limit 5` 和 `devecocli docs read "<返回的文档 ID>"`。离线资料与云端可能有版本差异，最终以目标 SDK 声明和编译结果核实。

## 检查与运行

- 优先沿用工程已有脚本和锁文件。常见命令为 `ohpm install`、`devecocli check lint` 和 `devecocli build`。检查构建产物是否签名，区分编译成功、设备安装和实际运行。设备清单用 `devecocli emulator list`、`hdc list targets`。
- 本地 `deveco-mcp` 按工程配置。新工程可在根目录用 `devecocli init --agent codex --mcp --project .`。项目已构建后，用 `check` 检查 `files`，用 `hover`、`definition` 或 `references` 查符号。先确认服务实际暴露的工具。旧技能引用的 CodeGenie 名称或 `build_project` 可能不存在，构建和调试可转用官方 CLI。
- 原生构建使用 NDK 自带 `build-tools\cmake\bin`、`build\cmake\ohos.toolchain.cmake`，按 ABI 使用独立输出目录。通过 NDK 的 `llvm-readelf` 检查 ELF 架构和动态库依赖。

[华为命令参考](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-deveco-cli-options/) · [开发者知识 MCP](https://developer.huawei.com/consumer/cn/doc/start/hosknowledgemcp-0000002664603963/) · [HarmonyOS Agent Skills](https://gitcode.com/HarmonyOS_Skills/harmonyos-agent-skills)
