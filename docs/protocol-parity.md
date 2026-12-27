# Hiddify v6.2.1 协议兼容性

对应[安卓版功能清单](android-parity.md)的 26a、26b。鸿蒙的 JSON 编辑器目前能新建 **16 类出站和 4 类客户端端点**。Windows 受控回环已通过 SSH 登录和 HTTPS 转发、AmneziaWG 握手和双向 UDP。ShadowTLS、Juicity、Mieru、TrustTunnel 已通过解析和本地启动检查，尚待配套服务验证。26b 点名的九种协议在安卓版手机选择器中都有入口，鸿蒙暂未开放这些独立节点。

## 如何判定安卓版可选

核对 [App v6.2.1](https://github.com/hiddify/hiddify-app/tree/51df8c8fff8b2fc1b7a7d40cf83c8da3a3cc66f5) 的手机端源码和随包资源，以及该标签锁定的 [Core bb574df](https://github.com/hiddify/hiddify-core/tree/bb574df75ae6f703420e1748657eecc2e9fff9ce) 和 [hiddify-sing-box 5a7894c](https://github.com/hiddify/hiddify-sing-box/tree/5a7894ca3148a27fc2eab43709dab7c6f13c63e8)。下文的“可选”指能在手动新建页点选。未安装发布版 APK 逐协议实测，也未核验发布包内所有二进制依赖。

1. [手动添加](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/add/add_profile_modal.dart#L242-L252)打开[空白配置](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/pages/manual_profile_page.dart#L61-L74)，编辑器再打开[协议选择器](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/widgets/config_editor.dart#L160-L170)。
2. 编辑器从 [Flutter 资源包](https://github.com/hiddify/hiddify-app/blob/v6.2.1/pubspec.yaml#L201-L203)读取[配置描述](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/config_editor_data.dart#L13-L20)。对该标签的 [config_schema.json](https://github.com/hiddify/hiddify-app/blob/v6.2.1/assets/config_editor/config_schema.json) 按 [ConfigSchema 的规则](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_schema.dart#L48-L64)展开 `$defs.Outbound` 和 `$defs.Endpoint`，在各自类别里按 `type` 去重。选择器根据随包资源列出类型，无需运行中的核心返回可用清单。
3. [排除隐藏类型](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_document.dart#L325-L341)后剩 **32 个出站条目和 11 个端点条目**。同名 `hlazy` 分属两类，`snell` 的两个变体只算一个出站。[分组逻辑](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/pages/protocol_picker_page.dart#L30-L57)把未列入 `protocolCatalog` 的类型放到“其他”，[卡片点击](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/pages/protocol_picker_page.dart#L139-L153)直接返回所选类型。这个计数包含内部占位项和旧格式。

### 核心构建差异

安卓版可使用[发布的 AAR](https://github.com/hiddify/hiddify-app/blob/v6.2.1/Makefile#L508-L513)或[从子模块构建](https://github.com/hiddify/hiddify-app/blob/v6.2.1/Makefile#L572-L576)，[Gradle](https://github.com/hiddify/hiddify-app/blob/v6.2.1/android/app/build.gradle#L175-L203)检查 sing-ffi 绑定。上游默认的 [Makefile](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/Makefile#L16-L41) 合并 `CORE_TAGS`、`PROTOCOL_TAGS`、`SERVICE_TAGS` 和 `NAIVE_TAGS`，[Android 目标](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/Makefile#L134-L159)经 [sing-ffi](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/platform/ffi/ffi.json#L11-L28)使用这组标签。`NAIVE=0` 可关闭 Naive。

鸿蒙的 [Build-Core.ps1](../tools/Build-Core.ps1#L37-L58)锁定上述核心和子模块，取 `CORE_TAGS` 并追加 `with_openvpn,with_sstp,with_masque`，为 `arm64-v8a` 与 `x86_64` 生成 `libhdygo.so`。两端都包含 `with_quic`、`with_wireguard`、`with_awg`。判断可用性还须查[核心注册表](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/registry.go#L108-L165)、对应的构造函数和[本项目允许的节点类型](../native/go/subscription.go#L391-L464)。例如 [Sudoku 的占位实现](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/h_sudoku_stub.go#L23-L27)也能注册类型，创建节点时才会报未编译。

## 26a　已接入的节点与验证边界

[表单生成器](../tools/Generate-ProtocolForms.cjs#L5-L25)按核心描述提取字段，[ProtocolDraft](../entry/src/main/ets/profiles/ProtocolDraft.ets#L280-L286)按文档格式控制选择范围。JSON 可新建下表 20 类。分享链接表单覆盖首行 11 类，Clash 表单覆盖首行除 Snell 外的 10 类。导入器另有转换路径，例如带 `hk` 的 SSH 链接已通过解析测试。

| 安卓可选类型 | 鸿蒙实现 | 已有证据与待验项 |
| --- | --- | --- |
| 出站 `vless`、`vmess`、`trojan`、`shadowsocks`、`hysteria2`、`tuic`、`anytls`、`hysteria`、`snell`、`socks`、`http` | 可导入、编辑、选用 | [表单往返](../tools/Test-ProfileDetails.cjs#L184-L226)及核心解析。已有订阅的联网结果只适用于实际使用的节点，未逐一验证全部协议与传输组合 |
| 端点 `wireguard`、`openvpn-client`、`sstp-client` | 客户端模式，限制系统接口和本地路径 | [真机受控对端](proxy.md#分应用名单规则组端点和诊断包)已认证并收到隧道数据，Windows [回环](../native/test/vpn_peers_windows.go)有双向 UDP。测试对端未提供公网出口 |
| 出站 `ssh` | 需要可信主机公钥 `host_key`，接受密码或内联私钥，拒绝 `private_key_path` | 缺公钥拒绝导入，[公钥不匹配](../native/test/profile_graph_windows.go#L234-L296)时在用户认证前终止。[公钥匹配](../native/test/profile_graph_windows.go#L298-L423)后通过临时密码登录和 HTTPS 请求，仅允许转发至指定回环服务，其他端口已验证拒绝。内联私钥登录待验 |
| 出站 `shadowtls` | 启用 TLS，v2 和 v3 要求密码。保留[分层配置](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/shadowtls_layer.go#L10-L25)的依赖关系 | v2 本地启动通过。待验对应服务及上层代理的组合转发 |
| 出站 `juicity` | [依赖 `with_quic`](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/quic.go#L26-L31)，要求 UUID、密码和服务端口 | 本地启动通过。待验 QUIC 握手、证书校验和数据传输 |
| 出站 `mieru` | 校验账号与 `portBindings`，区分 TCP、UDP、单端口和端口范围 | TCP 单端口样例启动通过。待验多端口与 UDP 传输 |
| 出站 `trusttunnel` | 校验账号、端口与 TLS | 本地启动通过。待验服务端证书、认证失败和双向传输 |
| 端点 `awg` | AmneziaWG 使用独立类型。[上游拒绝](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/wireguard/endpoint.go#L59-L62)将 AWG 参数放在普通 WireGuard 端点上。鸿蒙[禁止监听端口和集成 TUN](../native/go/profile_graph.go#L84-L96) | [独立 AWG 对端](../native/test/vpn_peers_windows.go#L219-L319)使用锁定的 `amneziawg-go/v3`、非默认握手参数和内存网卡。已通过握手及[隧道内 UDP 往返](../native/test/vpn_peers_windows.go#L323-L409)校验 |

新增六类的[启动用例](../native/test/profile_graph_windows.go#L116-L169)在本地创建并关闭会话。SSH 和 AWG 另有回环测试，只使用临时生成的身份材料及本机测试服务，未验证鸿蒙真机到公网服务的连接。按需拨号的协议可能直到首个业务请求才会认证。真实服务验收还应检查错误凭据不会回落直连、切网后能恢复，以及断开后的路由清理。

### 独立配置与服务商链路

| 安卓入口 | 鸿蒙当前范围 | 还需处理 |
| --- | --- | --- |
| `warp` 端点 | [服务商链路](../native/go/provider.go#L182-L202)提供 WARP 自动、WireGuard、AmneziaWG、MASQUE 模式 | 未开放任意独立 `warp` 端点。注册、状态隔离及授权需要保留 |
| `psiphon` 出站 | 链路内校验用户授权并[限制数据目录](../native/go/provider.go#L253-L265) | 未开放任意独立配置。需限制[文件路径和远程列表](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/option/psiphon.go)，并处理[多项冲突](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/builder.go#L235-L249) |
| `masque` 出站、`masque-client` 端点 | 已编入 `with_masque`，仅经 WARP 的 MASQUE 模式提供服务商链路 | 未开放独立出站或端点。需另验各自身份、证书、DNS 和路由行为 |

[服务商回环](proxy.md#服务商共享与设置迁移)验证了配置和模拟链路，未用真实服务商账号联网。普通订阅不能代替用户同意注册或登录。

**Serverless 会暴露本机网络的公网地址。** 安卓在[保存配置后识别](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/data/profile_repository.dart#L480-L483)，`direct` 在手动协议选择器中隐藏。鸿蒙只把没有端点或其他代理、启用了 TLS 分片或 FinalMask 的直连配置作为独立选项，混合订阅中的直连不能成为候选或后备。导入或切换到该配置须[在前台明确同意](../entry/src/main/ets/pages/Index.ets#L2019-L2033)，且 VPN 已断开、断网保护与链式代理均关闭。[更新与编辑](../entry/src/main/ets/profiles/ProfileStore.ets#L474-L480)阻止在直连与代理之间变更类型。[核心](../native/go/chain.go#L41-L51)还会检查标记和冲突设置，[回环](../native/test/profile_graph_windows.go#L85-L115)覆盖拒绝与混合订阅隔离。

## 26b　安卓可选、鸿蒙尚未开放的独立节点

下表按建议验证顺序排列。Android 入口列使用源码里的分组名和类型名。鸿蒙构建未开启下列九项对应的可选标签。Tor 的注册不依赖标签，需另外核验运行程序。

| 协议 | 安卓手机入口 | 上游默认构建和实际依赖 | 鸿蒙接入前需验证 |
| --- | --- | --- | --- |
| OpenConnect | `other` · 端点 `openconnect` | `with_openconnect`，[客户端](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/openconnect/client.go#L21-L29)依赖 `sing-openconnect`，注册端点和 DNS | 先测用户态设备、证书和交互认证。拒绝配置指定的[外部检查程序路径](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/openconnect/client.go#L89-L111) |
| IKEv2 | `other` · 端点 `ikev2-client`，隐藏服务端 | `with_ikev2`，[客户端](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/ikev2/client.go#L15-L27)依赖 `sing-ikev2`，另有 DNS 注册 | 验证 UDP 套接字保护、认证、分配的地址与 DNS，以及切网重连 |
| ShadowQUIC | `popular` · 出站 `shadowquic` | `with_shadowquic`，[传输层](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/transport/shadowquic/client.go#L10-L18)使用 `jls-quic-go` 和 `jls-tls` | 现有 `with_quic` 不会开启该实现。需测双架构编译、对端握手、UDP 收发和丢包恢复 |
| Sudoku | `unblock` · 出站 `sudoku` | `with_sudoku`，[客户端](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/sudoku/outbound.go#L40-L81)调用仓库内的 `transport/sudoku` | 验证配置兼容、配对服务、TLS 选项与断开清理 |
| Bond | `other` · 出站 `bond` | `with_bond`，[构造函数](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/bond/outbound.go#L42-L80)按配置创建多条内嵌出站并检查上下行权重 | 递归限制子节点，验证聚合对端、部分链路失败和关闭回收。现有自动负载均衡不能替代 Bond |
| Tailscale | `other` · 端点 `tailscale` | `with_tailscale` 和一组 `ts_omit_*` 标签，[tsnet.Server](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/tailscale/endpoint.go#L135-L203)依赖[本地替换的模块](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/go.mod#L321)，有[登录等待逻辑](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/tailscale/endpoint.go#L429-L452) | 处理登录回调、状态目录隔离、退出与撤销。检查单个 VPN 下的路由、DNS 及登录地址脱敏 |
| Naive | `unblock` · 出站 `naive` | 默认 `with_naive_outbound`，[客户端](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/naive/outbound.go#L1-L17)导入 `cronet-go` 和 `cronet-go/all` | [依赖声明](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/go.mod#L233-L257)列出 Android 及 Linux musl 库。未确认鸿蒙双架构可链接和加载，需检查 ABI、包体与内存 |
| Call | `unblock` · 出站 `call` | `with_call`，[客户端](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/call/outbound.go#L40-L55)需要平台、入会地址及匹配的模式，部分传输依赖 [headless-client / WebRTC](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/transport/call/headlessapi/webrtc.go#L1-L16) | 需受控测试会话、明确第三方连接授权、入会地址脱敏，并验证取消重试和关闭 |
| Tor | `unblock` · 出站 `tor` | [注册表](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/registry.go#L118-L121)直接注册。默认标签含 `with_embedded_tor`，但[构造函数](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/tor/outbound.go#L45-L83)使用 `bine` 的启动配置并调用 [tor.Start](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/tor/outbound.go#L137-L147) | 在该版本未查到标签对应的嵌入式进程实现。[bine v0.2.0](https://github.com/cretz/bine/blob/v0.2.0/tor/tor.go#L231-L243)未指定进程创建器或路径时会查找 `tor`。安卓发布包是否带有可用程序待核验。鸿蒙不接受订阅指定可执行文件 |

### 其他可见条目和插件

| 安卓选择器中的条目 | 当前结论 |
| --- | --- |
| `dnstt`、`masterdns`、`soar`、`gooserelay` 出站 | [注册表](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/registry.go#L128-L132)直接注册。实现分别依赖 vaydns、MasterDnsVPN、Soar、GooseRelayVPN，可核对[模块替换](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/go.mod#L339-L390)。鸿蒙未开放，需分别核实 DNS 或中继流量的去向、授权、套接字保护和真实服务 |
| `tunnel_client` 端点 | [构造函数](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/tunnel/client.go#L38-L62)还会创建内嵌出站。鸿蒙未开放，需先验证嵌套节点限制和配对服务 |
| `xray`、`tailcat` 出站 | [Xray 构造函数](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/protocol/hiddify/xray/outbound.go#L27-L33)直接返回未实现。上游默认未开启 `with_tailcat`，[Tailcat 占位实现](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/tailcat_stub.go#L23-L27)返回未编译。均无依据列为安卓已能联网的协议 |
| `wireguard_legacy` 出站、`hlazy` 出站和端点 | [旧 WireGuard 转换](https://github.com/hiddify/hiddify-core/blob/bb574df75ae6f703420e1748657eecc2e9fff9ce/v2/config/parser.go#L198-L203)和[延迟创建的内部占位类型](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/registry.go#L158-L165)。不另计独立代理服务 |

- **传输选项**　`mkcp` 和 `xdrive` 属于 `V2RayTransport`。安卓版[快速向导](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/profile/config_editor/model/config_document.dart#L435-L436)未列它们，默认核心分别通过 [with_kcp](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/h_kcp.go) 和 [with_xdrive](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/include/h_xdrive.go)注册。鸿蒙[表单生成器](../tools/Generate-ProtocolForms.cjs#L81-L85)会读取传输字段，当前构建未启用这两种实现，不能根据表单推断可用。
- **Shadowsocks 插件**　[SIP003](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/transport/sip003/plugin.go#L28-L38)按名称查找已注册构造函数。当前可查到 [obfs-local](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/transport/sip003/obfs.go#L17-L19) 和 [v2ray-plugin](https://github.com/hiddify/hiddify-sing-box/blob/5a7894ca3148a27fc2eab43709dab7c6f13c63e8/transport/sip003/v2ray.go#L21-L23) 的内置注册。其他插件名需要另查转换与实现，不能据分享链接中的插件参数承诺支持。

## 后续验收顺序

1. 先为 ShadowTLS、Juicity、Mieru 和 TrustTunnel 准备受控服务，再对 26a 新增的六类协议做真机验收。分别核对认证、双向收发、重连和断开清理。同步补齐独立服务商的授权、目录隔离和失败处理。
2. 优先尝试 OpenConnect、IKEv2、ShadowQUIC 和 Sudoku。前两项可复用现有客户端端点的验证流程，后两项可分别检查独立的传输实现。每次只改变一组构建标签，记录两个 ABI 的产物增量、加载结果、峰值内存和首个请求结果。
3. 再评估 Bond、Tailscale 和其余需要嵌套出站或登录的类型。Naive、Call、Tor 分别以鸿蒙可加载的 Cronet、已授权测试会话、可核验的运行程序为前提。目前没有这些项目的鸿蒙资源实测值。

在已准备好固定版本上游源码和工具链的 Windows 工作区，可复跑以下离线检查。测试使用脱敏数据，不需要连接手机或导入个人订阅。

```powershell
node tools/Test-ProfileDetails.cjs --core
node tools/Test-Profiles.cjs
node tools/Test-ProfileActions.cjs
pwsh -NoProfile -File .\native\test\Test-Loopback.ps1
```
