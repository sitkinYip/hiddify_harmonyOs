# Hiddify Android v6.2.1 → HarmonyOS 功能对照清单

2026-12-27 复核。基准为 [GitHub 通用版 Android 手机端 v6.2.1](https://github.com/hiddify/hiddify-app/releases/tag/v6.2.1)（预发布，App [51df8c8](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5)）。该标签锁定的 [Core bb574df](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) 与本项目一致。

本次按[手机页面入口](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/go_router/routing_config_notifier.dart)、平台条件和核心调用核对当前 ArkUI、ArkTS、Go 工作区，结合[已有真机及离线记录](proxy.md#验证记录)。未安装 Android APK 逐屏实测。按意外直连风险、日常使用频率和功能依赖排序，同级从上往下做。编号对应待办组，包含部分实现和待验证的项目。

| 优先级 | 待办组数 | 优先解决的问题 |
| --- | ---: | --- |
| P0 | 0 | 原 3 组已实现并完成[关键路径真机复测](proxy.md#断网保护连接中应用设置与导入结果)，保留平台边界说明 |
| P1 | 0 | 04–13 已接入。分应用、规则组、端点和诊断包的[验收记录](proxy.md#分应用名单规则组端点和诊断包)区分真机、受控对端和脚本测试 |
| P2 | 11 | 测速和编辑是否方便、复杂分流和链式代理能否按需配置 |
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
| 14 | [手动测速与节点列表](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/proxies-and-stats.md) | **部分**。单个或全部节点手测固定下载 256 KiB、上传 128 KiB。补上传／下载／双向、每向 1／5／10／50 MB、[最快前 5／10／20／50 个或全部](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/widget/upload_test_dialog.dart)、排队状态和清除结果，按流量和最近使用排序、保存偏好、清除历史及信号样式。「隐藏不可用」目前按延迟失败判断，另需区分配置解析失败 |
| 15 | [订阅下载与批量维护](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_parser.dart) | **部分**。补单独 HTTP(S) 代理与订阅链接判别、外部唤起时突出实际域名、多文件逐项认证、逐条勾选清理长期失败的订阅、下载失败时的备用路径及提示。[文件导入](../entry/src/main/ets/profiles/ProfileFiles.ets#L176-L194)还需补 BMP、GIF 和 WebP 二维码图片识别。评估订阅级测速地址、IP 查询、分片、链式代理、Keep Top 和 QUIC 覆盖项，保留用户自身限制 |
| 16 | [配置编辑器](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/profile/config_editor) | **部分**。补扫码或粘贴追加到已有配置、按重复／不安全／不可读分类清理和撤销、单独分享节点及其依赖、从节点另存本地再编辑。扩大结构化表单范围，YAML、Xray 等当前主要靠原文编辑 |
| 17 | [内置规则](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/route_rules/notifier/rules_notifier.dart#L25-L164) | **部分**。国内和广告库已可用。缺其他地区、系统服务直连及恶意软件、钓鱼、挖矿域名和恶意／钓鱼 IP 分类。Android 新规则列表默认启用局域网和地区绕过，鸿蒙默认关闭。系统服务名单需按鸿蒙重做 |
| 18 | [DNS 与全局路由](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/routing_options_page.dart#L555-L624) | **部分**。远程与直连 DNS 各有五档解析策略，当前只接受 DoH 上游。补本地解析、TCP、UDP 和裸 IP、路由前解析目标、针对代理流量阻断 QUIC。全局路由仍是 IPv6 开关，缺「仅 IPv4／优先 IPv4／优先 IPv6」三档 |
| 19 | [第二订阅自动选优](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/settings.md#chain-hop-from-another-subscription) | **部分**。当前可从同一或另一订阅指定固定一跳。补把整份订阅作为前置或落地的独立节点组，在组内自动选优或手选，组失效时明确报错 |
| 20 | [WARP 和 Psiphon](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/chain_options_page.dart) | **部分，联网待验证**。已有授权、模式及部分地区选项。补 WARP 许可、端点与扫描、MTU、噪声和协议参数，Psiphon 保持服务器、协议、配对和 OSL 选项，以及链路详情切区、失败后深度搜索 |
| 21 | [本地代理和局域网共享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/inbound_options_page.dart) | **缺失**。补纯代理模式、HTTP / SOCKS 混合端口、VPN 并开本地端口、认证、独立共享端口、来源 IP 白名单和分享码。「绕过局域网」只影响路由。Clash API 端口设置单独评估 |
| 22 | [设置迁移](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/settings_page.dart)和[快速设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/router/bottom_sheets/widgets/quick_settings_modal.dart) | **部分**。已有重置、快速设置自定义和断网保护快捷项。补 JSON 文件／剪贴板导入、匿名和完整导出，提示敏感字段。按已实现能力增加服务模式、局域网分享和链式代理快捷项 |
| 23 | [通知与系统操作](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/src/main/AndroidManifest.xml) | **部分，系统入口待验证**。现有[可选通知](../entry/src/main/ets/notifications/TunnelNotice.ets)展示累计流量并可打开应用。补动态速率、通知断开、系统快捷开关、长按图标连接／断开／切换，保留防误断约束 |
| 24 | [受保护配置与分享](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/common/qr_code_dialog.dart) | **部分**。已有独立口令解锁。补 Encodify 编解码、加密订阅链接、本应用配置公钥展示、按授权分享原密文、整份或字段加密及限制接收范围。仅绑定官方应用密钥的配置需服务商为本客户端另行签发 |

## P3　扩展能力与平台适配

| 编号 | 功能 | 鸿蒙现状和剩余差异 |
| --- | --- | --- |
| 25 | [高级网络与 TLS](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/settings/overview/sections) | **部分，平台待验证**。已有系统 VPN、gVisor 和可调 MTU。补严格路由、排除 TUN 网段、可选网络栈、证书库和 Android 的 TLS fake-TTL 选项。评估无法识别应用的流量策略、Wi‑Fi 与蜂窝并用及移动数据用量提示 |
| 26 | [其他协议](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_document.dart#L296-L340) | **部分**。按需求逐个验证 AWG、IKEv2、OpenConnect、SSH、ShadowTLS、Juicity、独立 WARP / Psiphon 等。上游表单可选、鸿蒙双架构能编译、订阅能解析、实际能连通分别验收 |
| 27 | [订阅卡片与免费目录](https://github.com/hiddify/hiddify-app/tree/v6.2.1/lib/features/profile) | **部分**。补距上次更新时长、流量用尽／不限量和到期状态、Serverless 与兼容性升级提示。免费目录目前隐藏要求额外功能的条目，缺按应用地区与备用源获取、确认后应用所需选项及 12 小时周期 |
| 28 | [首次引导](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/intro/widget/intro_page.dart)和[通用设置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/settings/overview/sections/general_page.dart) | **部分**。已有浅色、深色、跟随系统和触感反馈。补语言、地区、纯黑主题、跟随系统减少动画、后台运行指引和核心内存限制 |
| 29 | [关于和更新](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/about/widget/about_page.dart) | **部分**。已有核心版本。补反馈、源码、社区、条款、隐私、版本检查及测试版渠道。自行签名场景先提供版本提示和更新说明 |
| 30 | [桌面卡片与外部控制](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/platforms.md#android) | **缺失，平台待验证**。多尺寸卡片、自定义按钮、切换配置、外部控制开关。现有订阅链接唤起只用于导入 |
| 31 | [FilterNet](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/filternet.md) | **缺失**。断开时按需生成、保存及分享完整网络报告。日常连通性和泄漏检查见 08 |

## 已实现的主流程

以下勾选只覆盖写明的范围。尚未对齐的细节见上表编号。

- [x] **导入与管理**　[扫码、相册、粘贴、手输、外部链接和文件](../entry/src/main/ets/profiles/ProfileInputs.ets)，支持一次最多 16 个文件、ZIP 文本合并、重复确认、改名、置顶、排序、另存副本、查看用量与到期日。见 03、15、27。
- [x] **编辑与筛选**　[配置详情](../entry/src/main/ets/components/HdyProfileDetails.ets)支持原文、JSON 格式化、11 类协议和 9 种传输的表单、增删改与去重。按名称正则、协议、旗帜地区、不安全和重复项[长期筛选](../entry/src/main/ets/components/HdyProfileFilter.ets)。见 09、12、16、26。
- [x] **身份、授权与分享**　可设置 User-Agent、HTTPS Basic 认证和按域名区分的可选 HWID。支持独立口令授权、复制、二维码、系统分享、文件导出和发送订阅链接到电视。二维码上限 2048 字节。见 24。
- [x] **更新和重连**　[单条、批量、进度收起、失败重试、长期失败暂停与清理](../entry/src/main/ets/profiles/ProfileManagement.ets)。按订阅指定周期、跟随服务端或关闭，前台每 15 分钟检查。切换订阅或当前配置及固定跳内容变更时重连，批量更新最多重连一次。见 02、15。
- [x] **连接与测速**　[双栈 VPN、HTTPS 回包验证](../entry/src/main/ets/vpn/VpnController.ets)、切网复查、切后台保持、划卡清理、[节点搜索与热切换](../entry/src/main/ets/components/HdyNodes.ets)、延迟及双向带宽测试。见 01、04–08、14。
- [x] **自动选择与首页**　覆盖[官方七种目标](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/singbox/model/singbox_config_enum.dart#L150-L184)，另保留固定首个，可选自动池、固定池、轮询、一致性哈希、会话保持和最低延迟。[首页](../entry/src/main/ets/pages/Index.ets)显示实际节点名和旗帜，均衡时标注「最近分配」。上下行数字是本次累计流量，速率变化用于按钮光效。
- [x] **连接诊断**　[健康面板、出口、服务可用性和活动连接](proxy.md#连接健康和活动连接)，包括 IP 类型及风险分。[路由试算、泄漏检查和断开时网络检查](proxy.md#路由试算与泄漏检查)按需启动。见 04–08。
- [x] **大订阅**　[Keep Top](proxy.md#keep-top)按订阅保存，支持自动筛选、手选、固定、休眠和唤醒。见 09。
- [x] **分流与 DNS**　[按应用范围](proxy.md#应用清单)、默认出站、绕过局域网、域名／正则、协议、源和目标地址及端口、JSON / SRS 规则集。国内和广告库支持手动与定时更新。[双 DoH、Fake DNS、两侧独立解析策略](advanced-routing.md)已接入。见 10、11、17、18。
- [x] **链路与 TLS**　固定节点前置或落地，支持分片、SNI 大小写和填充。见 19、20、25。

## 验证范围与保留差异

| 项目 | 当前证据或选择 |
| --- | --- |
| 订阅与调度 | [真机导入、批量与重连](proxy.md#订阅管理实测)已验证。[15 分钟前台检查](proxy.md#前台调度与分流复测)真机间隔 900,005 毫秒，触发一次更新。未承诺锁屏或划卡后继续更新订阅。电视传送只测了回环接收器，口令与 35 份表单样例用合成配置验证 |
| 自动选择与分流 | [轮询、一致性哈希、会话保持](proxy.md#首个节点和负载均衡实测)和[首页显示](proxy.md#首页节点显示复测)有真机记录，均衡可同时存在多个出口。[Fake DNS 与内置库更新](proxy.md#fake-dns-与内置规则更新实测)已测，后台回调由调试命令触发，未等自然多日周期 |
| 网络与链路 | [真机切网、锁屏 10 分 21 秒](proxy.md#节点与待机实测)及[固定两跳](proxy.md#分应用两跳与带宽)通过。未覆盖过夜待机、每种协议的公网连通、每个应用的出口或 WARP / Psiphon 真实服务 |
| 应用清单 | 目标机普通调试签名下沿用安装脚本同步、手动导入和离线匹配，目录是快照。包名存在于目录不能证明当前连接的来源 |
| 配置边界 | [长期筛选](https://github.com/hiddify/hiddify-app/blob/v6.2.1/docs/profiles.md)零匹配时，官方允许全部运行，鸿蒙保留上次可用配置并提示。嵌套下载、读取任意本机文件和服务商覆盖用户限制不默认开放。仍受保护的配置禁用原文编辑和分享 |
| 不计入手机缺口 | 桌面托盘、全局热键、路由器模式、桌面专用受信 Wi‑Fi、Apple 开关及电视接收端。官方[默认隐藏的服务商按钮](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/core/model/constants.dart#L73)也未列入。在线分析和第三方崩溃上报留作独立隐私决策 |
