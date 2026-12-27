# Hiddify Android v6.2.1 → HarmonyOS 功能对照清单

2026-12-27 复核。基准为 [GitHub 通用版 Android 手机端 v6.2.1](https://github.com/hiddify/hiddify-app/releases/tag/v6.2.1)（预发布，App [51df8c8](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5)）。该标签锁定的 [Core bb574df](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) 与本项目一致。本轮改动建立在鸿蒙版本 [df100c5](https://github.com/sitkinYip/hiddify_harmonyOs/commit/df100c58f2fd4799c3ce3de15857c0c8a02ce142) 之上。

P0–P2 的 01–24 保留历史真机记录。本轮覆盖 P3 三批工作。开发机、模拟器与 API 26 手机的证据分开记录，见[真机回归](p3-verification.md)。

本次核对了标签中的 `lib/`、`android/` 和 `pubspec.yaml` 共 743 个文件的版本，沿[手机路由](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/go_router/routing_config_notifier.dart)、平台条件和核心调用对照 ArkUI、ArkTS 与 Go。Android 端依据源码，未安装 APK 逐屏实测。鸿蒙端的[真机、回环和模拟测试](#验证范围与保留差异)分开记录。

## P3　实现与待验证项

沿用 25–31 的主题编号，字母区分可独立交付的部分。32–37 是本次从旧功能中拆出的差异。共 13 组，拆为 16 项开发工作和 5 项评估。每表从上往下排，验收建议包含针对鸿蒙的适配。

| 顺序 | 项数 | 范围 |
| --- | ---: | --- |
| [第一批](#第一批-订阅节点与设置反馈) | 4 | 订阅额度和期限、节点风险、导入及更新反馈、跨端设置差异 |
| [第二批](#第二批-常用操作与桌面卡片) | 7 | 第三方落地切换、分组测速、卡片、编辑分享、引导、免费目录、反馈 |
| [第三批](#第三批-网络兼容通用设置与报告) | 5 | 路由与网络栈、独立协议、外观、版本更新、FilterNet |
| [单独评估](#需先验证平台能力或决定是否开放) | 5 | 应用归属、双网与证书库、额外协议、系统入口、外部控制 |

### 第一批 订阅、节点与设置反馈

| 编号 | Android v6.2.1 依据 | HarmonyOS 现状与待验项 |
| --- | --- | --- |
| 27a | [订阅状态](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/widget/profile_tile.dart#L706-L749)与[用量解析](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_parser.dart#L439-L465) | [订阅卡片](../entry/src/main/ets/components/HdyProfileCard.ets)显示用量、剩余时间和距上次更新时长。[额度判断](../entry/src/main/ets/profiles/ProfileQuota.ets)覆盖过期、耗尽、长期、非负小数、未提供与明确不限量。中英文均有合成样本测试。 |
| 33 | [节点风险](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/widget/insecure_proxy.dart#L15-L23)与[升级提示](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/widget/proxy_tile.dart#L145-L153) | [节点行和详情](../entry/src/main/ets/profiles/NodeDiagnostics.ets)区分明文、无加密、弱算法和跳过证书校验。[核心](../native/go/probes.go)在实际握手发现旧协议后才上报升级提醒。折叠屏和真机均验证明文警告，旧版 REALITY 对端仍待验。 |
| 34a | [添加时选周期](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/add/add_profile_modal.dart#L286-L357)、[取消和重试](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/add/widgets/loading.dart#L14-L70)、[批量进度](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/overview/profiles_update_dialog.dart#L532-L572) | 添加前可选跟随、关闭或自定周期。[下载](../entry/src/main/ets/profiles/Subscription.ets)支持取消、重试和脱敏错误，批量进度可收起再打开。合成测试覆盖迟到结果、部分成功、认证与解锁、失败保留旧配置。真机已测自定义周期、关闭、慢速下载取消、HTTP 503 重试成功和重复地址提示。真机批量更新 2/2，修正收起再开后仍显示旧计数的问题，模拟器已验证进度连续刷新。 |
| 36 | [跨端设置迁移](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/data/config_option_repository.dart#L722-L763)的差异预览 | [导入预览](../entry/src/main/ets/settings/SettingsExchange.ets)按项显示应用、保留和跳过的设置。实验栈需要再次确认，不自动授权服务商或开放外部控制端口。真机导出匿名设置并从剪贴板预览，取消后保留原配置。 |

### 第二批 常用操作与桌面卡片

| 编号 | Android v6.2.1 依据 | HarmonyOS 现状与待验项 |
| --- | --- | --- |
| 37 | [第三方服务落地](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/chain.go#L331-L346)跟随[主节点选择器](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/builder.go#L351-L371) | [服务商链路](network-stacks.md#第三方服务链路)支持落地时主组手选、自动、均衡和在线切换。两种顺序有本地替身验证，失败不退回单跳。主节点测速不能代表服务商出口性能。真实 WARP、Psiphon 联网与离线测速仍待验。 |
| 35 | [首页节点操作](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/active/active_proxy_card.dart#L306-L402)和[各节点组测速](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/overview/proxies_overview_page.dart#L108-L120) | [首页](../entry/src/main/ets/components/HdyHomeNode.ets)显示名称和协议，支持详情、按需查出口、测速和长按进入链路设置。第二订阅在线测速、详情和清空独立，前置节点不单独查公网出口。规则组按主订阅节点共享测量值。折叠屏已核对第二组切换、风险和返回路径。真机用本机副本测试落地代理，第二组单节点延迟、双向带宽及清除带宽后保留延迟均通过。 |
| 30a | [桌面配置卡](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/widget/HomeWidget.kt#L919-L965)和[每卡按钮排序](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/widget/WidgetConfig.kt#L13-L59) | [卡片设置](../entry/src/main/ets/switchform/HdyCardEditor.ets)按实例保存按钮、顺序和隐私。支持选择和更新订阅、延迟与用量、跳转节点。手机模拟器已加 2×4 卡并验证配置和隐藏。真机 2×2 与 2×4 均通过两项按钮添加、调序和移除。1×2 未在该真机添加。 |
| 34b | [新建多节点配置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/pages/manual_profile_page.dart#L21-L35)和[文件分享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/common/qr_code_dialog.dart#L870-L886) | [新建与编辑](../entry/src/main/ets/components/HdyProfileDetails.ets)支持搜索、连续添加、扫码／粘贴、清理和撤销。分享保留标题，支持文件和精简二维码，保留受保护配置限制。折叠屏验证新建、协议列表、SSH 表单。真机已验证扫码、粘贴、去重、撤销、内容二维码及调起系统文件分享面板后取消。 |
| 28a | [首次引导](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/intro/widget/intro_page.dart#L124-L205)与语言 | [引导](../entry/src/main/ets/settings/HdyWelcome.ets)支持地区建议、手选、DNS 说明和开源代码许可。服务条款、隐私政策使用发行渠道的正式链接，未配置时隐藏。老用户保留设置。支持跟随系统、简体中文和英文，深层编辑器及部分提示仍有中文。两种模拟器分别覆盖首次进入和升级。 |
| 27b | [免费目录](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/notifier/profile_notifier.dart#L546-L572)和[公共资源备用源](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/hiddifycore/hiddify_core_service.dart#L267-L290) | [免费目录](../entry/src/main/ets/components/HdyImportOptions.ets)按地区加载、允许重试和 12 小时刷新，额外服务条款独立确认。[公共备用源](../entry/src/main/ets/profiles/PublicGithub.ets)仅对指定目录、推荐应用名单和版本查询生效。真机打开免费目录并显示 3 行，未接受服务条款或导入。备用源单独用受控样本验证。 |
| 29a | [关于与版本](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/about/widget/build_versions.dart#L11-L47)、[反馈](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/crash_report/widget/crash_report_dialog.dart#L104-L158) | [关于](../entry/src/main/ets/settings/HdyAbout.ets)展示当前应用和核心版本及可用的提交信息。支持复制、鸿蒙版源码、原版源码与原版开源代码许可。自签包查询[鸿蒙版 GitHub Releases](https://github.com/sitkinYip/hiddify_harmonyOs/releases)，[华为分发渠道](development.md#发行渠道)独立处理更新与反馈。[反馈](../entry/src/main/ets/settings/HdyFeedback.ets)支持时间范围、问题描述、脱敏预览和主动分享。打开[鸿蒙版 Issues](https://github.com/sitkinYip/hiddify_harmonyOs/issues) 时不附带报告，需手动提交。真机已核对临时描述与预览，未发出。 |

### 第三批 网络兼容、通用设置与报告

| 编号 | Android v6.2.1 依据 | HarmonyOS 现状与待验项 |
| --- | --- | --- |
| 25a | [严格路由、TUN 排除网段与网络栈](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/inbound_options_page.dart#L59-L84) | [四种栈](network-stacks.md)通过 Windows 回环。默认 gVisor，sing15、混合、系统栈仍属实验，保存和导入须确认。[排除网段](../entry/src/main/ets/settings/TunnelOptions.ets)按系统路由处理，断网保护期间暂停。严格路由没有等效系统开关。四栈均已在真机通过双栈 HTTPS，默认栈另通过 Wi-Fi 与蜂窝往返。 |
| 26a | [独立配置和协议表单](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/pages/protocol_picker_page.dart#L26-L52) | [协议矩阵](protocol-parity.md)列明可新建的 20 类、表单格式和实际证据。新增 SSH、ShadowTLS、Juicity、Mieru、TrustTunnel、AWG 和需确认的 Serverless 直连。独立 WARP、Psiphon、MASQUE 未开放，服务商链路不计作独立导入。 |
| 28b | [通用设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/general_page.dart#L26-L95)和[减少动态效果](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/app/widget/app.dart#L148-L175) | [纯黑主题与动态效果](../entry/src/main/ets/settings/Experience.ets)、低电量暂停装饰动画、后台指引和可选[核心内存预算](../native/go/budget.go)已接入。预算不等同于系统进程内存上限。真机锁屏 90 秒，VPN 进程与路由保持，收发计数增加。未测整夜耗电。 |
| 29b | [更新检查](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/app_update/notifier/app_update_notifier.dart#L23-L110) | [版本检查](../entry/src/main/ets/settings/ReleaseInfo.ets)支持手动、可选定期检查、预发布渠道和跳过版本。仅匹配本项目发布记录，自签安装保留同签名覆盖提示。真机手动检查返回暂无新版。未下载或安装更新，真实发布流程待验。 |
| 31 | [FilterNet 完整网络报告](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/filternet/widget/filternet_report_page.dart#L25-L147) | [FilterNet](../entry/src/main/ets/components/HdyFilterNet.ets)仅在断开时主动启动，四阶段进度、停止、连接时中止、离线预览、保存和分享 HTML 已接入。真机在 Wi‑Fi 下完成真实检测、取消重启、预览、保存和打开系统分享面板。未向外发送报告。 |

### 需先验证平台能力或决定是否开放

| 编号 | 范围 | 评估结论与待验项 |
| --- | --- | --- |
| 32 | [单条规则按应用匹配](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/route_rules/overview/rule_page.dart#L155-L177)与[未归属流量策略](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/routing_options_page.dart#L614-L624) | [按来源应用匹配](owner-routing.md)已在 API 26 真机跑通。两个应用的双栈 TCP、UDP 首包 UID 共 8 项全部正确。反查包名需要特权，开发包使用电脑同步的 24 小时本机对照。只允许拦截或代理，未知来源跳过直连。两应用互换规则后，双栈 TCP 和 UDP 共 16 项均按预期拦截或转发。 |
| 25b | [证书库](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/singbox/model/singbox_config_enum.dart#L127-L142)、[TLS 选项](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/tls_tricks_page.dart#L29-L43)及[双网并用](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/bg/BondedNetworks.kt#L32-L40) | 系统、Chrome 和 Mozilla 证书库已分别在真机通过双栈请求。Wi‑Fi 与蜂窝切换沿用原功能。未接入双网同时分配、fake-TTL，迁移时提示未支持项。 |
| 26b | [额外构建依赖](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/Makefile#L18-L41) | [构建与协议差异](protocol-parity.md)逐项核对 OpenConnect、IKEv2、Tor、Naive、ShadowQUIC、Sudoku、Bond、Call、Tailscale 等的安卓版选择入口和构建条件。尚未在鸿蒙启用。能选不代表发布包可以完成握手。 |
| 30b | [控制中心磁贴](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/bg/TileService.kt#L55-L102)、[系统常开 VPN](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/AndroidManifest.xml#L242-L254)与[通知](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/bg/ServiceNotification.kt#L273-L284) | 通知可独立控制速率与名称，名称默认隐藏。保留单通知、桌面卡、长按与划卡断开。当前 API 26 未确认普通应用可注册同等系统磁贴和常开 VPN，未添加主动退出后的自动拉起。 |
| 30c | [其他应用发起连接操作](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/ShortcutActivity.kt#L36-L65)及[Clash 控制端口](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/general_page.dart#L125-L133) | 保留有凭票的卡片、系统快捷方式与外部链接预览。未开放任意应用代为连接或 Clash 管理端口。已有 HTTP / SOCKS5 监听用于代理，不提供管理权限。 |

协议范围按[实际构建标签](../tools/Build-Core.ps1#L42-L44)与安卓端动态加载的协议描述核对。[分类表](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_document.dart#L296-L340)只提供候选项。每种协议分别记录安卓入口、鸿蒙双架构编译、导入与编辑往返、受控对端连接及公网验证。

## 已交付的 01–24

以下保留原来的 P0、P1、P2 分组和编号，便于查找历史验收范围。上方 P3 记录本轮实现和保留差异。

### P0　已实现的连接保护、配置生效和导入反馈

| 编号 | 功能 | 鸿蒙现状 | 实测与边界 |
| --- | --- | --- | --- |
| 01 | [断网保护](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/kill_switch/widget/kill_switch_page.dart) | [ArkUI 保护设置](../entry/src/main/ets/settings/KillSwitchEditor.ets)、长按防误断、局域网例外、自定义分流、快捷开关和故障接管 | 无效节点阻断、切回原订阅、长按断开和保护开启时划卡退出通过。仅在系统 VPN 已接管且仍存续时有效 |
| 02 | [连接中应用网络设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/notifier/config_option/config_option_notifier.dart#L24-L55) | [热加载路由及常规 DNS](../native/go/reload.go)，不支持热更新的选项在原网卡重启核心。应用范围和 MTU 需重建系统 VPN | 域名拦截和取消、DNS 优先级、切换保护和重启核心通过。热加载影响新连接。重建网卡时可能直连，已开启保护时须先确认 |
| 03 | [订阅部分导入与失败说明](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/notifier/profile_notifier.dart) | [原生解析统计](../native/go/subscription.go)与[脱敏反馈](../entry/src/main/ets/profiles/ProfileReport.ets)覆盖添加、编辑、刷新和批量操作。分类区分无效、协议或选项不支持、依赖和筛选 | 真机已核对部分导入与失败并存。未得到逐项原因时只展示首个已知问题。更新零可用时保留原配置。支持范围见 12、26a 和 26b |

Android 的[阻断服务](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/bg/KillSwitch.kt)在切换或故障时接管流量并丢弃。鸿蒙由 [VPN 扩展](../entry/src/main/ets/vpn/HiddifyVpnAbility.ets)保留网卡并切换到阻断引擎。普通切后台保持，划卡退出断开。系统撤销 VPN 或结束扩展后无法维持阻断，未在真机强杀系统服务。

### P1　日常连接、排障与常用订阅

| 编号 | 功能 | 鸿蒙现状和剩余差异 |
| --- | --- | --- |
| 04 | [首页连接健康](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/connection/widget/connection_health_sheet.dart) | **已接入**。[首页复测与健康面板](../entry/src/main/ets/components/HdyHealth.ets)展示延迟、分跳状态、链路开关、无可用节点提示与切回最快入口。首页可切换策略。落地模式测完整链路 |
| 05 | [节点详情与真实出口](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/dialog/widgets/proxy_info_dialog.dart) | **已接入**。点旗或长按看协议、端口、故障和升级提示。按需查服务器和出口 IP、地区、机构、ASN，支持[四种旗帜](node-flags.md)。按节点或自动组当前成员运行[上游 21 项检测](../native/overlay/metadata_hcore.go)，允许只选部分。受保护配置隐藏服务器 |
| 06 | [活动连接](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/connections.md) | **已接入**。[实时列表](../entry/src/main/ets/components/HdyConnections.ets)展示目标、协议、速率、流量、规则和逐连接出站链，支持搜索、关闭单条和全部。应用归属可选，受系统及连接寿命限制。路由试算另见 07 |
| 07 | [路由试算](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/connections/widget/route_test_card.dart) | **已接入**。[活动连接中的试算卡片](../entry/src/main/ets/components/HdyRouteTest.ets)接收域名、IP、端口或链接，可指定包名及 TCP / UDP。展示 DNS 回答、解析服务器、命中规则、拒绝原因和出站链。试算可触发 DNS 查询，嗅探结果需用真实连接复核 |
| 08 | [泄漏检查](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/leak_test/widget/leak_test_page.dart)与[断开时网络检查](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/network-check.md) | **已接入**。[首页盾牌](../entry/src/main/ets/components/HdyLeakTest.ets)可对比直连、IPv4 / IPv6、DNS、STUN 和分流例外，提供服务选择、浏览器检测入口、时区提示和 BT 客户端检测。断开时按需检查 HTTP、两类 DNS、TLS、QUIC 和 IPv6。检测触发和第三方请求范围见[说明](proxy.md#路由试算与泄漏检查) |
| 09 | [大订阅 Keep Top](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/proxy/keep_top) | **已接入**。[每份订阅](../entry/src/main/ets/components/HdyKeepTop.ets)可保留最快 N 个、有响应、手选或全部节点，支持地区、延迟上限、协议、传输、REALITY、快速筛选和够数即停。用户和订阅均未指定时[默认保留 5 个](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_parser.dart#L822-L831)。[核心](../native/go/keeptop.go)负责休眠、复测、补位、固定和唤醒 |
| 10 | [分应用名单](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/app_based_routing/overview) | **已接入**。[仅代理与绕过](../entry/src/main/ets/settings/AppRouting.ets)分别保存手选和排除，支持停用恢复、按地区推荐、每日刷新、本地匹配、导入导出和清空。安装目录使用[本机快照](proxy.md#应用清单) |
| 11 | [规则分组与排序](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/route_rules) | **已接入**。[混合排序、规则集引用和规则节点组](advanced-routing.md#匹配顺序)，支持按订阅固定节点、自动或均衡、规则整套导入导出及重置。无法保证识别来源的进程和包名条件会明确拒绝导入 |
| 12 | [订阅结构与独立端点](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/profiles.md) | **已接入**。[订阅依赖图](../native/go/profile_graph.go)保留可用的组、出站和隐藏转接。独立 WireGuard、OpenVPN、SSTP 客户端支持导入，登录和证书确认按端点隔离。保留仍有效的用户选择，凭据不随分享导出 |
| 13 | [核心日志与诊断包](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/logs-and-diagnostics.md) | **已接入**。[日志页](../entry/src/main/ets/components/HdyLog.ets)提供来源、级别、容量、搜索、暂停、单条复制、清空、10 分钟跟踪和上次异常提示。[本地诊断包](proxy.md#日志与诊断)只记录结构化摘要，无自动外发 |

**实现依赖**

- 06 由[进程内流量管理器](../native/go/connections.go)返回逐连接数据，保持外部 Clash API 关闭。真机和回环覆盖范围见[记录](proxy.md#连接健康出口和活动连接实测)。
- 12 使用[构建脚本](../tools/Build-Core.ps1)在发布版 `CORE_TAGS` 上增加 `with_openvpn`、`with_sstp` 和 `with_masque`。WireGuard 使用原有标签。客户端端点与组的解析、组装、转接和认证分别验证，其他协议见 26a、26b。

### P2　提升节点管理、配置兼容和网络控制

| 编号 | 功能 | 鸿蒙现状和剩余差异 |
| --- | --- | --- |
| 14 | [手动测速与节点列表](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/proxies-and-stats.md) | **已接入**。手测支持上传、下载、双向和每向 1／5／10／50 MB，可选单节点、搜索结果、最快前 5／10／20／50 个或全部。支持排队、停止、清除结果、流量与最近使用排序、清除历史、信号样式及无效配置筛选 |
| 15 | [订阅下载与批量维护](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_parser.dart) | **已接入**。区分 HTTP(S) 代理和订阅，显示来源，逐文件认证和解锁，逐项清理长期失败的订阅，增加核心备用下载、BMP／GIF／WebP 识别与订阅级参数。为保护凭据，备用下载不把订阅地址交给第三方镜像，外部测速、IP 服务和落地代理要单独确认 |
| 16 | [配置编辑器](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/profile/config_editor) | **已接入**。扫码和粘贴追加、分类清理、撤销、带依赖分享、另存本地并继续编辑。支持 14 类 JSON、11 类链接和 10 类 Clash 节点表单。可识别的 YAML 和 Xray 仅读取时预转换，编辑节点后保存为 JSON。超过 1 MiB 或无法转换的配置仍用原文编辑 |
| 17 | [内置规则](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/route_rules/notifier/rules_notifier.dart#L25-L164) | **已接入**。七个地区和「其他」、鸿蒙系统服务直连、广告与恶意软件／钓鱼／挖矿域名和恶意／钓鱼 IP 拦截。随包 19 份规则，支持更新。四个地区用本国域名后缀配合 IP 库，见[来源和差异](advanced-routing.md) |
| 18 | [DNS 与全局路由](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/routing_options_page.dart#L555-L624) | **已接入**。系统 DNS、TCP、UDP、裸 IP、TLS、QUIC、HTTPS、预设回退、路由前解析和全局仅 IPv4／优先 IPv4／优先 IPv6。保留两侧独立解析策略、Fake DNS 和旧配置。自定义及系统 DNS 不自动回退到公共服务 |
| 19 | [第二订阅自动选优](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/settings.md#chain-hop-from-another-subscription) | **已接入**。选择另一份订阅作为前置或落地，节点页切换主组、第二订阅和规则组。支持独立自动选优、手选、Keep Top 和延迟检测。失效时拒绝请求，不降为单跳。仍保留同一份订阅固定一跳 |
| 20 | [WARP 和 Psiphon](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/chain_options_page.dart) | [前置和落地参数](../entry/src/main/ets/settings/ProviderOptions.ets)分开保存。WARP 许可、内置端点查找、自定义端点、MTU、噪声、MASQUE、AmneziaWG，Psiphon 地区、协议、配对、OSL、保持服务器、失败后深度搜索。仅在获授权的链路启用。落地选主节点的限制见 37，未连接公网服务商 |
| 21 | [本地代理和局域网共享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/inbound_options_page.dart) | [纯代理](../entry/src/main/ets/vpn/LocalProxy.ets)、VPN 共用本机端口、HTTP / SOCKS 混合监听、独立共享端口、密码、来源白名单和二维码。纯代理由应用进程持有。没有另开 Clash 控制端口 |
| 22 | [设置迁移](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/settings_page.dart)和[快速设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/bottom_sheets/widgets/quick_settings_modal.dart) | [JSON 文件和剪贴板](../entry/src/main/ets/settings/SettingsExchange.ets)导入、匿名及完整网络设置导出。快捷项增加服务模式、局域网共享、前置和落地。订阅、规则文件及系统授权不随设置迁移 |
| 23 | [通知与系统操作](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/AndroidManifest.xml) | 开启 VPN 状态通知后申请[数据传输长时任务](../entry/src/main/ets/notifications/TransferTask.ets)，一条通知展示速率与累计流量，支持断开。长按图标可连接、断开或切换。[桌面卡片](../entry/src/main/ets/switchform/SwitchCard.ets)有 1×2、2×2、2×4 三种尺寸，圆形电源键与方形停止键支持后台操作，横卡显示实际节点和上下行速率。保留防误断和划卡退出。见 30a–30c |
| 24 | [受保护配置与分享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/common/qr_code_dialog.dart) | [核心](../native/go/profile_protection.go)处理七种 Encodify 编码、加密链接、整份或敏感字段加密、接收者和解密权限。公钥在通用设置中生成，私钥留在 HUKS。已保护的配置只分享原密文。官方专属密钥仍需服务商重新签发 |

### 已实现的主流程

以下勾选只覆盖写明的范围。尚未对齐的细节见上表编号。

- [x] **导入与管理**　[扫码、相册、粘贴、手输、外部链接和文件](../entry/src/main/ets/profiles/ProfileInputs.ets)，支持一次最多 16 个文件、ZIP 文本合并、重复确认、改名、置顶、排序、另存副本、查看用量与到期日。见 03、15、27a、27b。
- [x] **编辑与筛选**　[配置详情](../entry/src/main/ets/components/HdyProfileDetails.ets)支持原文、JSON 格式化、协议与传输表单、扫码追加、分类清理和撤销。按名称正则、协议、旗帜地区、不安全和重复项[长期筛选](../entry/src/main/ets/components/HdyProfileFilter.ets)。见 09、12、16、26a、26b。
- [x] **身份、授权与分享**　可设置 User-Agent、HTTPS Basic 认证和按域名区分的可选 HWID。支持独立口令授权、复制、二维码、系统分享、文件导出和发送订阅链接到电视。二维码上限 2048 字节。见 24。
- [x] **更新和重连**　[单条、批量、进度收起、失败重试、长期失败暂停与清理](../entry/src/main/ets/profiles/ProfileManagement.ets)。按订阅指定周期、跟随服务端或关闭，前台每 15 分钟检查。切换订阅或当前配置及固定跳内容变更时重连，批量更新最多重连一次。见 02、15。
- [x] **连接与测速**　[双栈 VPN、HTTPS 回包验证](../entry/src/main/ets/vpn/VpnController.ets)、切网复查、切后台保持、划卡清理、[节点搜索与热切换](../entry/src/main/ets/components/HdyNodes.ets)、延迟及双向带宽测试。见 01、04–08、14。
- [x] **自动选择与首页**　覆盖[官方七种目标](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/singbox/model/singbox_config_enum.dart#L150-L184)，另保留固定首个，可选自动池、固定池、轮询、一致性哈希、会话保持和最低延迟。[首页](../entry/src/main/ets/pages/Index.ets)显示实际节点名和旗帜，均衡时标注「最近分配」。上下行数字是本次累计流量，速率变化用于按钮光效。
- [x] **连接诊断**　[健康面板、出口、服务可用性和活动连接](proxy.md#连接健康和活动连接)，包括 IP 类型及风险分。[路由试算、泄漏检查和断开时网络检查](proxy.md#路由试算与泄漏检查)按需启动。见 04–08。
- [x] **大订阅**　[Keep Top](proxy.md#keep-top)按订阅保存，支持自动筛选、手选、固定、休眠和唤醒。见 09。
- [x] **分流与 DNS**　[按应用范围](proxy.md#应用清单)、默认出站、绕过局域网、域名／正则、协议、源和目标地址及端口、JSON / SRS 规则集。地区、系统和威胁库支持手动与定时更新。[多种 DNS 上游、Fake DNS、两侧独立解析策略](advanced-routing.md)已接入。见 10、11、17、18。
- [x] **链路与 TLS**　固定节点或另一份订阅前置或落地，支持分片、SNI 大小写和填充。见 19、20、25b、37。
- [x] **代理、共享与设置迁移**　[本机 HTTP / SOCKS5、独立共享端口、匿名设置导入导出](proxy.md#服务商共享与设置迁移)，快捷设置可调整服务模式、共享和两种链路方向。见 21、22、36。
- [x] **桌面操作与后台运行**　[卡片开关、长按菜单、速率通知和长时任务](proxy.md#卡片与长时任务复测)。已有授权时可直接点卡片按钮，点信息区进入应用。见 23、30a、30b。

## 验证范围与保留差异

| 项目 | 当前证据或选择 |
| --- | --- |
| 真机记录 | [保护、配置生效及导入](proxy.md#断网保护连接中应用设置与导入结果) · [分应用、规则组、端点和诊断包](proxy.md#分应用名单规则组端点和诊断包) · [测速与编辑器](proxy.md#测速订阅与编辑器实测) · [地区规则、DNS 与第二订阅](proxy.md#地区规则dns-与第二订阅实测) |
| 后台与卡片 | [真机复测](proxy.md#卡片与长时任务复测)覆盖 2×2 与 2×4 卡片、冷启动、跨锁屏连接超过 12 分钟、单条通知和划卡释放网卡与双栈路由。1×2 未单独真机验收。卡片冷启动可能没有最近任务，可从通知或卡片断开。长时任务仍受系统调度限制，不能保证整夜保活 |
| 服务商与共享 | [20–24 验证明细](proxy.md#服务商共享与设置迁移)。WARP / Psiphon 采用受控对端。HTTP 和 SOCKS5 经过真机回环及 USB 转发，未向局域网开放端口。尚待验证真实服务商与同一局域网的第二台设备 |
| 订阅与调度 | [真机导入、批量与重连](proxy.md#订阅管理实测)已验证。[15 分钟前台检查](proxy.md#前台调度与分流复测)真机间隔 900,005 毫秒，触发一次更新。未承诺锁屏或划卡后继续更新订阅。电视传送只测了回环接收器，口令与 35 份表单样例用合成配置验证 |
| 自动选择与分流 | [轮询、一致性哈希、会话保持](proxy.md#首个节点和负载均衡实测)和[首页显示](proxy.md#首页节点显示复测)有真机记录，均衡可同时存在多个出口。[Fake DNS 与内置库更新](proxy.md#fake-dns-与内置规则更新实测)已测，后台回调由调试命令触发，未等自然多日周期 |
| 网络与链路 | [真机切网、锁屏 10 分 21 秒](proxy.md#节点与待机实测)及[固定两跳](proxy.md#分应用两跳与带宽)通过。尚未测试过夜待机，公网连通未覆盖所有协议，也未逐个应用核对出口 |
| 应用清单 | 目标机普通调试签名下沿用安装脚本同步、手动导入和离线匹配，目录是快照。包名存在于目录不能证明当前连接的来源 |
| 配置边界 | 订阅设备标识默认关闭，启用后限 HTTPS。[长期筛选](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/profiles.md)零匹配时，官方允许全部运行，鸿蒙保留上次可用配置并提示。嵌套下载、读取任意本机文件和服务商覆盖用户限制不默认开放。受保护的配置禁用原文编辑和明文分享，保留原密文分享入口 |
| 不计入手机缺口 | 桌面托盘、全局热键、路由器模式、桌面专用受信 Wi‑Fi、Apple 开关及电视接收端。官方[默认隐藏的服务商按钮](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/model/constants.dart#L73)也未列入。在线分析和第三方崩溃上报留作独立隐私决策 |
