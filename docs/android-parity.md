# Hiddify Android v6.2.1 → HarmonyOS 功能对照清单

2026-12-27 复核。基准为 [GitHub 通用版 Android 手机端 v6.2.1](https://github.com/hiddify/hiddify-app/releases/tag/v6.2.1)（预发布，App [51df8c8](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5)）。该标签锁定的 [Core bb574df](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) 与本项目一致。

本次按[手机页面入口](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/go_router/routing_config_notifier.dart)、平台条件和核心调用核对当前 ArkUI、ArkTS、Go 工作区，结合[已有真机及离线记录](proxy.md#验证记录)。未安装 Android APK 逐屏实测。按意外直连风险、日常使用频率和功能依赖排序，同级从上往下做。编号对应待办组，包含部分实现和待验证的项目。

| 优先级 | 待办组数 | 优先解决的问题 |
| --- | ---: | --- |
| P0 | 0 | 原 3 组已实现并完成[关键路径真机复测](proxy.md#断网保护连接中应用设置与导入结果)，保留平台边界说明 |
| P1 | 0 | 04–13 已接入。分应用、规则组、端点和诊断包的[验收记录](proxy.md#分应用名单规则组端点和诊断包)区分真机、受控对端和脚本测试 |
| P2 | 0 | 14–24 已接入。见[测速与编辑器](proxy.md#测速订阅与编辑器实测)、[地区规则和第二订阅](proxy.md#地区规则dns-与第二订阅实测)及[服务商、共享与设置迁移](proxy.md#服务商共享与设置迁移)。系统入口采用鸿蒙桌面卡片，公网服务商未实连 |
| P3 | 7 | 高级网络能力、其他协议、外观与系统集成 |

## P0　已实现的连接保护、配置生效和导入反馈

| 编号 | 功能 | 鸿蒙现状 | 实测与边界 |
| --- | --- | --- | --- |
| 01 | [断网保护](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/kill_switch/widget/kill_switch_page.dart) | [ArkUI 保护设置](../entry/src/main/ets/settings/KillSwitchEditor.ets)、长按防误断、局域网例外、自定义分流、快捷开关和故障接管 | 无效节点阻断、切回原订阅、长按断开和保护开启时划卡退出通过。仅在系统 VPN 已接管且仍存续时有效 |
| 02 | [连接中应用网络设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/notifier/config_option/config_option_notifier.dart#L24-L55) | [热加载路由及常规 DNS](../native/go/reload.go)，不支持热更新的选项在原网卡重启核心。应用范围和 MTU 需重建系统 VPN | 域名拦截和取消、DNS 优先级、切换保护和重启核心通过。热加载影响新连接。重建网卡时可能直连，已开启保护时须先确认 |
| 03 | [订阅部分导入与失败说明](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/notifier/profile_notifier.dart) | [原生解析统计](../native/go/subscription.go)与[脱敏反馈](../entry/src/main/ets/profiles/ProfileReport.ets)覆盖添加、编辑、刷新和批量操作。分类区分无效、协议或选项不支持、依赖和筛选 | 真机已核对部分导入与失败并存。未得到逐项原因时只展示首个已知问题。更新零可用时保留原配置。新增协议支持另列在 12 |

Android 的[阻断服务](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/kotlin/com/hiddify/hiddify/bg/KillSwitch.kt)在切换或故障时接管流量并丢弃。鸿蒙由 [VPN 扩展](../entry/src/main/ets/vpn/HiddifyVpnAbility.ets)保留网卡并切换到阻断引擎。普通切后台保持，划卡退出断开。系统撤销 VPN 或结束扩展后无法维持阻断，未在真机强杀系统服务。

## P1　日常连接、排障与常用订阅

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
- 12 使用[构建脚本](../tools/Build-Core.ps1)在发布版 CORE_TAGS 上增加 with_openvpn 和 with_sstp。WireGuard 使用原有标签。客户端端点与组的解析、组装、转接和认证分别验证，其他协议范围仍见 26。

## P2　提升节点管理、配置兼容和网络控制

| 编号 | 功能 | 鸿蒙现状和剩余差异 |
| --- | --- | --- |
| 14 | [手动测速与节点列表](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/proxies-and-stats.md) | **已接入**。手测支持上传、下载、双向和每向 1／5／10／50 MB，可选单节点、搜索结果、最快前 5／10／20／50 个或全部。支持排队、停止、清除结果、流量与最近使用排序、清除历史、信号样式及无效配置筛选 |
| 15 | [订阅下载与批量维护](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_parser.dart) | **已接入**。区分 HTTP(S) 代理和订阅，显示来源，逐文件认证和解锁，逐项清理长期失败的订阅，增加核心备用下载、BMP／GIF／WebP 识别与订阅级参数。为保护凭据，备用下载不把订阅地址交给第三方镜像，外部测速、IP 服务和落地代理要单独确认 |
| 16 | [配置编辑器](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/profile/config_editor) | **已接入**。扫码和粘贴追加、分类清理、撤销、带依赖分享、另存本地并继续编辑。支持 14 类 JSON、11 类链接和 10 类 Clash 节点表单。可识别的 YAML 和 Xray 仅读取时预转换，编辑节点后保存为 JSON。超过 1 MiB 或无法转换的配置仍用原文编辑 |
| 17 | [内置规则](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/route_rules/notifier/rules_notifier.dart#L25-L164) | **已接入**。七个地区和「其他」、鸿蒙系统服务直连、广告与恶意软件／钓鱼／挖矿域名和恶意／钓鱼 IP 拦截。随包 19 份规则，支持更新。四个地区用本国域名后缀配合 IP 库，见[来源和差异](advanced-routing.md) |
| 18 | [DNS 与全局路由](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/routing_options_page.dart#L555-L624) | **已接入**。系统 DNS、TCP、UDP、裸 IP、TLS、QUIC、HTTPS、预设回退、路由前解析和全局仅 IPv4／优先 IPv4／优先 IPv6。保留两侧独立解析策略、Fake DNS 和旧配置。自定义及系统 DNS 不自动回退到公共服务 |
| 19 | [第二订阅自动选优](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/settings.md#chain-hop-from-another-subscription) | **已接入**。选择另一份订阅作为前置或落地，节点页切换主组、第二订阅和规则组。支持独立自动选优、手选、Keep Top 和延迟检测。失效时拒绝请求，不降为单跳。仍保留同一份订阅固定一跳 |
| 20 | [WARP 和 Psiphon](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/chain_options_page.dart) | [前置和落地参数](../entry/src/main/ets/settings/ProviderOptions.ets)分开保存。WARP 许可、内置端点查找、自定义端点、MTU、噪声、MASQUE、AmneziaWG，Psiphon 地区、协议、配对、OSL、保持服务器、失败后深度搜索。只在用户授权的链路启用，未连接公网服务商 |
| 21 | [本地代理和局域网共享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/inbound_options_page.dart) | [纯代理](../entry/src/main/ets/vpn/LocalProxy.ets)、VPN 共用本机端口、HTTP / SOCKS 混合监听、独立共享端口、密码、来源白名单和二维码。纯代理由应用进程持有。没有另开 Clash 控制端口 |
| 22 | [设置迁移](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/settings_page.dart)和[快速设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/bottom_sheets/widgets/quick_settings_modal.dart) | [JSON 文件和剪贴板](../entry/src/main/ets/settings/SettingsExchange.ets)导入、匿名及完整网络设置导出。快捷项增加服务模式、局域网共享、前置和落地。订阅、规则文件及系统授权不随设置迁移 |
| 23 | [通知与系统操作](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/AndroidManifest.xml) | [速率、累计流量和断开操作](../entry/src/main/ets/notifications/TunnelNotice.ets)，长按图标连接、断开或切换。系统开关使用[鸿蒙桌面服务卡片](../entry/src/main/ets/switchform/SwitchCard.ets)，没有添加控制中心磁贴。长按防误断仍生效 |
| 24 | [受保护配置与分享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/common/qr_code_dialog.dart) | [核心](../native/go/profile_protection.go)处理七种 Encodify 编码、加密链接、整份或敏感字段加密、接收者和解密权限。公钥在通用设置中生成，私钥留在 HUKS。已保护的配置只分享原密文。官方专属密钥仍需服务商重新签发 |

## P3　扩展能力与平台适配

| 编号 | 功能 | 鸿蒙现状和剩余差异 |
| --- | --- | --- |
| 25 | [高级网络与 TLS](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/settings/overview/sections) | **部分，平台待验证**。已有系统 VPN、gVisor 和可调 MTU。补严格路由、排除 TUN 网段、可选网络栈、证书库和 Android 的 TLS fake-TTL 选项。评估无法识别应用的流量策略、Wi‑Fi 与蜂窝并用及移动数据用量提示 |
| 26 | [其他协议](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_document.dart#L296-L340) | **部分**。按需求逐个验证 AWG、IKEv2、OpenConnect、SSH、ShadowTLS、Juicity、独立 WARP / Psiphon 等。上游表单可选、鸿蒙双架构能编译、订阅能解析、实际能连通分别验收 |
| 27 | [订阅卡片与免费目录](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/profile) | **部分**。补距上次更新时长、流量用尽／不限量和到期状态、Serverless 与兼容性升级提示。免费目录目前隐藏要求额外功能的条目，缺按应用地区与备用源获取、确认后应用所需选项及 12 小时周期 |
| 28 | [首次引导](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/intro/widget/intro_page.dart)和[通用设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/general_page.dart) | **部分**。已有浅色、深色、跟随系统和触感反馈。补语言、地区、纯黑主题、跟随系统减少动画、后台运行指引和核心内存限制 |
| 29 | [关于和更新](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/about/widget/about_page.dart) | **部分**。已有核心版本。补反馈、源码、社区、条款、隐私、版本检查及测试版渠道。自行签名场景先提供版本提示和更新说明 |
| 30 | [桌面卡片与外部控制](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/platforms.md#android) | **部分**。已有切换连接的桌面卡片，支持 1×2 和 2×2。待补自定义按钮、切换配置和授权的外部控制开关。订阅链接只用于预览和导入 |
| 31 | [FilterNet](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/filternet.md) | **缺失**。断开时按需生成、保存及分享完整网络报告。日常连通性和泄漏检查见 08 |

## 已实现的主流程

以下勾选只覆盖写明的范围。尚未对齐的细节见上表编号。

- [x] **导入与管理**　[扫码、相册、粘贴、手输、外部链接和文件](../entry/src/main/ets/profiles/ProfileInputs.ets)，支持一次最多 16 个文件、ZIP 文本合并、重复确认、改名、置顶、排序、另存副本、查看用量与到期日。见 03、15、27。
- [x] **编辑与筛选**　[配置详情](../entry/src/main/ets/components/HdyProfileDetails.ets)支持原文、JSON 格式化、协议与传输表单、扫码追加、分类清理和撤销。按名称正则、协议、旗帜地区、不安全和重复项[长期筛选](../entry/src/main/ets/components/HdyProfileFilter.ets)。见 09、12、16、26。
- [x] **身份、授权与分享**　可设置 User-Agent、HTTPS Basic 认证和按域名区分的可选 HWID。支持独立口令授权、复制、二维码、系统分享、文件导出和发送订阅链接到电视。二维码上限 2048 字节。见 24。
- [x] **更新和重连**　[单条、批量、进度收起、失败重试、长期失败暂停与清理](../entry/src/main/ets/profiles/ProfileManagement.ets)。按订阅指定周期、跟随服务端或关闭，前台每 15 分钟检查。切换订阅或当前配置及固定跳内容变更时重连，批量更新最多重连一次。见 02、15。
- [x] **连接与测速**　[双栈 VPN、HTTPS 回包验证](../entry/src/main/ets/vpn/VpnController.ets)、切网复查、切后台保持、划卡清理、[节点搜索与热切换](../entry/src/main/ets/components/HdyNodes.ets)、延迟及双向带宽测试。见 01、04–08、14。
- [x] **自动选择与首页**　覆盖[官方七种目标](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/singbox/model/singbox_config_enum.dart#L150-L184)，另保留固定首个，可选自动池、固定池、轮询、一致性哈希、会话保持和最低延迟。[首页](../entry/src/main/ets/pages/Index.ets)显示实际节点名和旗帜，均衡时标注「最近分配」。上下行数字是本次累计流量，速率变化用于按钮光效。
- [x] **连接诊断**　[健康面板、出口、服务可用性和活动连接](proxy.md#连接健康和活动连接)，包括 IP 类型及风险分。[路由试算、泄漏检查和断开时网络检查](proxy.md#路由试算与泄漏检查)按需启动。见 04–08。
- [x] **大订阅**　[Keep Top](proxy.md#keep-top)按订阅保存，支持自动筛选、手选、固定、休眠和唤醒。见 09。
- [x] **分流与 DNS**　[按应用范围](proxy.md#应用清单)、默认出站、绕过局域网、域名／正则、协议、源和目标地址及端口、JSON / SRS 规则集。地区、系统和威胁库支持手动与定时更新。[多种 DNS 上游、Fake DNS、两侧独立解析策略](advanced-routing.md)已接入。见 10、11、17、18。
- [x] **链路与 TLS**　固定节点或另一份订阅前置或落地，支持分片、SNI 大小写和填充。见 19、20、25。

## 验证范围与保留差异

| 项目 | 当前证据或选择 |
| --- | --- |
| 订阅与调度 | [真机导入、批量与重连](proxy.md#订阅管理实测)已验证。[15 分钟前台检查](proxy.md#前台调度与分流复测)真机间隔 900,005 毫秒，触发一次更新。未承诺锁屏或划卡后继续更新订阅。电视传送只测了回环接收器，口令与 35 份表单样例用合成配置验证 |
| 自动选择与分流 | [轮询、一致性哈希、会话保持](proxy.md#首个节点和负载均衡实测)和[首页显示](proxy.md#首页节点显示复测)有真机记录，均衡可同时存在多个出口。[Fake DNS 与内置库更新](proxy.md#fake-dns-与内置规则更新实测)已测，后台回调由调试命令触发，未等自然多日周期 |
| 网络与链路 | [真机切网、锁屏 10 分 21 秒](proxy.md#节点与待机实测)及[固定两跳](proxy.md#分应用两跳与带宽)通过。未覆盖过夜待机、每种协议的公网连通、每个应用的出口或 WARP / Psiphon 真实服务 |
| 应用清单 | 目标机普通调试签名下沿用安装脚本同步、手动导入和离线匹配，目录是快照。包名存在于目录不能证明当前连接的来源 |
| 配置边界 | [长期筛选](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/profiles.md)零匹配时，官方允许全部运行，鸿蒙保留上次可用配置并提示。嵌套下载、读取任意本机文件和服务商覆盖用户限制不默认开放。受保护的配置禁用原文编辑和明文分享，保留原密文分享入口 |
| 不计入手机缺口 | 桌面托盘、全局热键、路由器模式、桌面专用受信 Wi‑Fi、Apple 开关及电视接收端。官方[默认隐藏的服务商按钮](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/model/constants.dart#L73)也未列入。在线分析和第三方崩溃上报留作独立隐私决策 |
