# 高级分流与 DNS

已连接时保存路由、规则集、常规 DNS 或解析优先级，应用会自动加载并重新验证隧道。热更新后的规则作用于新连接，已建立的流量可能沿用原路径。更改 Fake DNS 工作模式、TLS 或链式代理等需要重新启动 Go 核心时，会复用当前网卡，已有连接可能中断。

开启[断网保护](proxy.md#断网保护)后默认暂停国内直连，「允许自定义分流」可恢复。连接中开启保护或关闭自定义分流时会在原网卡重启核心，结束已有直连会话。手动直连规则和默认出站仍然生效。修改应用范围或 MTU 要重建网卡，保护开启时需要确认短暂直连风险。

- 「设置 → 路由」可开启「国内直连」和「拦截广告」，两项默认关闭。开启国内直连会同时打开 DNS 分流，关闭国内直连会保留 DNS 设置。
- 「设置 → DNS」可分别选择远程 DNS 和直连 DNS。默认远程使用 Cloudflare，直连使用阿里 DNS。另有 Google、Quad9、DNSPod 和自定义 HTTPS 地址。支持主机名、IP、端口和路径，省略路径时用 `/dns-query`。地址不能包含凭证、查询参数或片段。
- 「设置 → 路由 → 自定义规则集 → 添加规则集」可选择本地文件或 HTTPS 直链，指定代理、直连或拦截。菜单可编辑、上移、下移和删除。远程规则集可手动更新，下载不跟随重定向。新文件先经 Go 校验，再保存并切换引用。

## 匹配顺序

分应用路由由系统决定哪些应用进入 VPN。在「设置 → 路由」里，手写规则、自定义规则集、内置规则可混合排序，首条命中生效。升级前未排序的配置沿用以下顺序。

1. 手工路由规则，按列表顺序。域名、后缀、关键词、RE2 正则和目标 IP 网段满足任一项即可，另设的来源、端口、网络和识别协议条件仍需满足。
2. 已启用的自定义规则集，按列表顺序。
3. 开启拦截广告时，先查 Hiddify 广告库，再查 SagerNet 补充广告库。
4. 开启国内直连时，先查 Hiddify 国内域名和国内 IP 库。未命中时，`c.mi.com`、`ru.ccb.com`、`shortconn.im.qcloud.com` 及其子域走代理，再查 SagerNet 补充域名库。这三条例外只约束补充库，已命中原版国内 IP 的连接仍然直连。
5. 已启用的系统服务直连和局域网绕过。系统服务按华为账号、推送、云服务等域名后缀匹配，同一域名下的其他服务也会直连。
6. 没有命中时使用默认出站。

单条规则可以引用已有规则集并附加端口、网络等条件。如果只希望在指定端口命中，可停用该规则集单独的路由条目，保留规则中的引用。

代理规则的节点筛选使用不区分大小写的 RE2 表达式。相同表达式共享一个组。组内可跟随自动选择策略、选最低延迟、负载均衡或固定到一个节点。选择按订阅保存，订阅更新后固定节点消失时回到组内自动选择。无匹配节点或使用安全链时走主代理。启用 Keep Top 后各组分别保留候选。

导入支持 v6.2.1 的规则 JSON 和路由分享链接。先核对预览和远程规则集来源，再选择追加或替换。追加的手写规则排在原有规则前。仅本机有的规则集文件不会随链接发送。含包名、进程或不认识的条件会拒绝导入，以免扩大直连范围。需要控制整个应用时用分应用路由。

核心优先处理禁用的 IPv6 流量、53 端口 DNS 和隧道探测。对 `cp.cloudflare.com`、`www.gstatic.com` 的 TCP 443 探测及这两个域名的解析固定走代理。

## DNS 与地址优先级

「设置 → DNS」中的远程和直连解析策略均默认「自动」。打开「按分流规则解析」后可单独设置直连策略。命中直连的域名使用直连 DNS，其余默认通过代理解析。关闭分流后，直连域名也使用远程 DNS 及其策略。直连 DNS 本身使用主机名时需由底层网络先解析该主机名。

| 策略 | 双栈环境下的行为 |
| --- | --- |
| 自动 | 允许 A 和 AAAA，沿用核心默认顺序 |
| 优先 IPv4 或优先 IPv6 | 核心同时查询两种地址时优先采用所选地址族，另一族仍可用 |
| 仅 IPv4 或仅 IPv6 | 只返回所选地址族，另一族的地址查询返回空结果 |

应用分别发出 A 和 AAAA 请求时，会自行决定先连哪个地址。「优先」不保证应用连接顺序。关闭全局 IPv6 后只返回 IPv4，重新开启后恢复之前的策略。命中拦截的域名在本地返回 NXDOMAIN。带端口、协议或来源条件的域名先走远程解析，实际出站按连接匹配。应用自行发出的加密 DNS 不属于 53 端口接管范围。

### Fake DNS

「Fake DNS」默认关闭，默认出站为「代理」时生效。已命中域名规则的请求和隧道探测仍按原规则解析。对其余 VPN 内的 A 和 AAAA 查询，核心从 `198.18.0.0/15` 与 `fc00::/18` 分配虚拟地址。应用连接时，核心先恢复原域名，再执行路由匹配。此时还没有真实目标 IP，依赖 IP 或网段分流的站点应补充域名规则。TXT 等非地址请求交给远程 DNS。

虚拟地址与域名的映射保存在应用私有目录的 `fakeip.db`，切网、断开和重连后继续使用。关闭功能后文件保留，VPN 拒绝这两个地址池中的旧地址，防止它们被当成真实目标或局域网地址转发。若应用继续使用旧缓存，可重启该应用后再试。从未开启过此功能的安装不额外拦截这两个网段。

策略选项对照 [Android v6.2.1 的 DNS 页](https://github.com/hiddify/hiddify-app/blob/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5/lib/features/settings/overview/sections/dns_options_page.dart)。[上游核心](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/builder.go#L568-L625)在部分双栈场景会把「仅 IPv4」降为优先 IPv4，并可保留显式 IPv6 策略。鸿蒙版对应用严格执行「仅」并优先遵守全局 IPv6 开关。鸿蒙版上游解析器限 HTTPS，Fake DNS 限默认代理下的 VPN 查询，映射独立于链式代理的设备缓存。

## 内置规则更新

在「设置 → 路由 → 内置规则库」点一行右侧的刷新按钮，或点「全部更新」。手动更新不会改变分流开关。规则库更新成功后会通知运行中的 VPN 加载新版本。若正在阻断，更新不会自动解除保护。

首次开启国内直连或广告拦截时，应用会检查对应库。默认每 5 天更新一次，也可选每天、每 7 天、每 30 天或关闭。每个库独立计时，只有启用的库会自动更新。应用回到前台后检查一次，之后每 15 分钟检查是否到期。后台通过[鸿蒙延迟任务](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/work-scheduler/)请求在有网络时每 6 小时检查一次，实际执行时间由系统安排。更新可能使用移动数据。失败后自动重试至少间隔 30 分钟，仍可手动重试。

更新时通过 GitHub API 读取 Hiddify 与 SagerNet 的规则分支版本。版本未变且文件完整时跳过下载。版本变化时按确定的提交位置下载该库全部文件，国内库 3 份，广告库 2 份。所有文件通过 Go 校验、写入成功后才切换该库的版本。更新失败保留原版本，文件缺失或大小异常时回退到随包规则。两库互不影响。下表的摘要只对应随包文件。

## 规则集兼容范围

最多 16 个自定义规则集，单文件不超过 12 MiB，SRS 解压后不超过 32 MiB。支持 sing-box 版本 1 至 5 的 JSON 与 SRS 目标匹配集。JSON 可使用 `domain`、`domain_suffix`、`domain_keyword`、`domain_regex`、`ip_cidr`。不接受逻辑嵌套、取反、应用名、进程、网络接口或出站动作。混合域名和 IP 的规则集只将域名部分用于 DNS。

## 内置数据

五份[打包文件](../entry/src/main/resources/rawfile/hdy-rules/)均保留上游原始内容。前三份来自 [hiddify-geo 567707f1](https://github.com/hiddify/hiddify-geo/tree/567707f18c1be7885c542879ae4b97006c56e225)，见 [GPL-3.0](hiddify-geo-LICENSE.txt)。后两份来自 [SagerNet/sing-geosite e3b748b8](https://github.com/SagerNet/sing-geosite/tree/e3b748b84f88df0a1b0fd793722aa91a12bf13bf)，见 [GPL-3.0-or-later 声明](sing-geosite-LICENSE.txt)及源数据 [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community) 的 [MIT 许可](v2fly-domain-list-LICENSE.txt)。

| 文件 | 上游路径 | Git blob | SHA-256 |
| --- | --- | --- | --- |
| geoip-cn.srs | country/geoip-cn.srs | `54efa41ad2186e66ed358c66273009233f8bca5b` | `07e4e5b84868c057ae3f50da8703d3a27c3a3bbb1a62652f7880d36c1eafb5f5` |
| geosite-cn.srs | country/geosite-cn.srs | `b0ba4aa6a8e49c667d92cc67025c5d51e9502c1a` | `4e424fc66570fe69889214d84a4109e17481a88448dc3e251060af661528c01d` |
| geosite-ads.srs | block/geosite-category-ads-all.srs | `4156f287e70b46ab936a1fd76b9ded902ed80f57` | `c3d334b05b5d909d3840db815bb895412e2b008aa78ed7589c67fe26d35134de` |
| geosite-cn-extra.srs | geosite-cn.srs | `937b28a0e08dd209fd9a8c0e708d8e0ebb02471f` | `07cba5f516b41210f91704c60dbeb040d1634ec88bdab15dbc12744dec547ef0` |
| geosite-ads-extra.srs | geosite-category-ads-all.srs | `988e39a160907a43fc0b61f37a967f98819edeb4` | `2e4cb012fde154b548ec755396c8eb84f345664201ffb986f123216b3ac91969` |

## 验证范围

Windows 上的 [DNS 回环测试](../native/test/fake_dns_windows.go)通过虚拟网卡发送 UDP 查询，并让本机 HTTP 代理检查 TCP 连接中的目标域名。已验证以下行为。

- 远程优先 IPv6 与直连优先 IPv4 可同时生效。两种「仅」策略会过滤另一地址族，全局 IPv6 关闭时覆盖 IPv6 策略。
- Fake DNS 自动模式可返回两族虚拟地址，两种「仅」模式只返回对应地址。虚拟地址查询和被过滤的请求均未到达上游，TXT 请求到达本机 HTTPS DNS。
- 模拟切网后原地址仍可连接。关闭再开启 Fake DNS 后，无需重发解析请求即可将旧地址还原为原域名。关闭期间检查了旧地址的拒绝规则。
- 有效的国内库与广告库版本可分别加载。拒绝非法路径、格式错误的版本号和缺少文件的版本。

Windows 上运行 [Test-Loopback.ps1](../native/test/Test-Loopback.ps1)。测试把[固定样本](../native/test/coverage_windows.go)交给运行中的 Hiddify 路由器，统一使用测试地址 `192.0.2.1`，避免国内 IP 规则掩盖域名缺项。样本域名不会被访问。以下结果只代表本地测试集。

| 样本 | 仅 Hiddify | 加入补充库和例外 |
| --- | --- | --- |
| 88 个国内常用域名 | 42 个直连 | 86 个直连 |
| 89 个境外及边界对照 | 1 个直连 | 1 个直连 |
| 20 个广告相关域名 | 14 个拦截 | 17 个拦截 |

`www.qq.com`、`www.taobao.com`、`www.jd.com`、`www.bilibili.com` 和 `www.huawei.com` 均已命中直连。`www.apple.com` 是原版已直连的境外对照。补充广告库的 1,671 个精确域名和后缀样本全部拦截，其中 224 个会命中补充直连库。另用本机双 HTTPS DNS 验证了 `www.qq.com` 选择直连解析，`ad.qq.com` 和 `ad.weixin.qq.com` 返回 NXDOMAIN，两个上游均未收到广告查询。

运行 [Test-GeoCoverage.ps1](../native/test/Test-GeoCoverage.ps1) 可比较两套补充库。首次从 GitHub 获取三个固定版本的对照文件并核验 SHA-256，已有缓存时可加 `-Offline`。脚本从 [SagerNet](https://github.com/SagerNet/sing-geosite/tree/e3b748b84f88df0a1b0fd793722aa91a12bf13bf) 和 [MetaCubeX](https://github.com/MetaCubeX/meta-rules-dat/tree/3136ff1071dc3189e43f31912dce6e48b63610ad/geo/geosite) 的 `geolocation-!cn` 提取精确域名和后缀，生成根域及 `www` 子域并去重。正则不生成样本。候选增量排除 Hiddify 原版已拦截或直连的域名。

| 境外规则来源 | 生成样本 | 原版直连 | MetaCubeX 新增直连 | SagerNet 新增直连 | SagerNet 加例外后新增直连 |
| --- | --- | --- | --- | --- | --- |
| SagerNet | 47,535 | 97 | 265 | 2 | 0 |
| MetaCubeX | 53,616 | 35 | 307 | 6 | 0 |

这里比较的是域名。单独用 `shortconn.im.qcloud.com` 搭配国内 IP `223.5.5.5` 测试时，Hiddify 原版 IP 规则优先生效，连接仍直连。
