# VPN 单条路由按来源应用匹配

**真机上可以按来源应用分别拦截和代理 TCP 与 UDP 流量。** 这是开发者调试包的实验功能。系统能在 VPN 收到首包时返回发起应用的 UID，但这台手机不允许普通调试应用用 UID 反查其他应用的包名。因此需要在可信电脑上为选定应用同步一次本机对照，有效期 24 小时。

## 真机结果

在 SGT-AL10、API 26 上用独立签名的 Owner A、Owner B 发出合成样本。两个实验分别验证了系统查询和实际路由。未用真实订阅作为本地测试服务。

| 实验 | 实测 | 能确认的范围 |
| --- | --- | --- |
| 独立 Owner VPN 收首包 | 两个应用分别发出 IPv4 和 IPv6 的 TCP SYN 与 UDP 数据报，8 项首包 UID 全部正确。每项查询用时 2–8 ms，包含随后尝试反查包名的时间 | UID 能在本组样本的路由决策前取得。独立 VPN 没有转发或回包 |
| 普通调试签名查包名 | 8 次 `getBundleNameByUidSync` 均返回权限错误 `201`。测试包按包名调用 `getBundleInfoSync` 查询其他应用也返回 `201` | 声明 `GET_BUNDLE_INFO` 仍无法读取这些第三方应用的信息 |
| Hiddify 主包分流 | A、B 访问相同双栈地址和端口。先让 A 走代理、拦截 B，再对调。两轮放行方的 TCP 与 UDP 在两个地址族都收到 `ACK`，拦截方 TCP 关闭、UDP 超时，代理未收到它的样本 | 已验证 ArkTS、原生桥、Go 路由和本地 SOCKS5 出站，两轮共 16 项。仅限合成流量和新连接 |

华为 [Network Kit](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-connection#getconnectowneruidsync23) 自 API 23 提供 `getConnectOwnerUidSync`，只允许 VPN 应用使用。[包管理接口](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-bundlemanager#bundlemanagergetbundlenamebyuidsync14) 对第三方调用者要求 `GET_BUNDLE_INFO_PRIVILEGED`。本机调试签名无法获得该权限，见[安装实验](proxy.md#调试签名能读取哪些应用信息)。

## 使用方法

1. 打开「设置 → 路由 → 分应用路由」。选择「全部应用」时，各应用可进入 VPN。选择「仅代理」时，要把准备按规则匹配的应用全部列入。选择「绕过」时，不能把它们排除。先保存这一步。**应用没有进入 VPN，就不会执行 VPN 内的路由规则。**
2. 确认手机已安装并启动过 Hiddify 调试包。用 USB 连接，在仓库根目录的 PowerShell 7 中运行以下命令。将示例包名换成本机实际安装的 HarmonyOS 包名。每次同步会**替换**整个来源对照，请一次列全所有启用规则要用的应用。

   ```powershell
   & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
   $device = Read-Host '目标 HDC 设备'
   $apps = @('org.example.reader', 'org.example.video')
   & .\tools\Sync-OwnerBindings.ps1 -Device $device -BundleName $apps
   ```

3. 在「设置 → 路由 → 路由规则」添加或编辑规则。选「代理」或「拦截」，展开「来源应用 · 实验」，搜索应用名或包名后勾选并保存。未选应用表示不限制来源。可同时限定目标、端口、网络、协议或规则集。检查规则顺序，避免被前面的普通规则先命中。
4. 使用 VPN 模式和有效代理节点。若已经连接，重新同步后请断开再连接，使核心采用最新对照。已有会话不会跟着电脑上的同步命令切换身份。若提示无法核对，请检查分应用范围、重装情况和对照有效期，再同步或停用相关规则。

只更新来源对照时，[Sync-OwnerBindings.ps1](../tools/Sync-OwnerBindings.ps1) 不会重写原有应用目录、图标、VPN 设置或订阅。若还需要更新[应用名和图标](proxy.md#应用清单)，可改用 `& .\tools\Sync-RoutingApps.ps1 -Device $device -OwnerBundleName $apps`。后者会重新同步应用目录。普通目录、手填包名、自定义显示名和导入文件都不能生成 UID 对照。

停用全部来源规则后，用 `& .\tools\Sync-OwnerBindings.ps1 -Device $device -Clear` 发送空对照。下次打开来源应用选择器时会读取空对照并清理旧文件。清空不会删除已保存规则，重新启用前仍须核对。

### 有效期、隐私和限制

- 来源对照最多 256 项。脚本只对主包和指定包读取本机包管理信息，将包名、UID、访问令牌 ID、签发时间和主包身份放入应用私有目录。应用校验后原子发布，只读取最新一代。拒绝同名、共享 UID、重复令牌、未来时间、损坏文件和主包身份不一致的结果。不会回退到较旧的对照。电脑临时文件在传送后清理。
- 24 小时从生成对照算起。连接前若任何启用规则需要的应用缺失、过期或权限检查失败，本次启动不会按缺失条件继续。连接期间的行为见下表。**卸载、重装、切换用户或分身后要重新同步**。系统可能复用 UID。检查原访问令牌的[联网权限](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-abilityaccessctrl#checkaccesstokensync10)有助于发现失效记录，但不能证明该 UID 仍属于原包。第三方应用默认[无法监听其他应用的卸载事件](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/commoneventmanager-definitions#common_event_package_removed)。不能把此功能当作强身份认证或系统级防火墙。
- 单条来源规则只对 VPN 入站生效，不覆盖本地 HTTP / SOCKS5 监听、转发给其他设备的连接或系统已排除的路由。纯代理模式、无服务器直连、直连动作和按进程名或路径匹配不支持此功能。拦截不能指定节点。代理可筛选节点，筛选结果必须非空，安全链不支持为来源应用指定节点。
- 导出规则会包含所选包名，不导出本机 UID 和令牌 ID。导入规则的包名条件会保留，但规则默认停用，需在路由列表打开开关、核对本机应用后再启用。Android 和 HarmonyOS 同一应用的包名可能不同。

## 首包处理和失败路径

[VPN 扩展](../entry/src/main/ets/vpn/SourceRules.ets)只加载启用规则所用的本机对照。启用来源条件后，核心用协议、VPN 源地址和端口、目标地址和端口查询归属。仅接受同一地址族的 TCP / UDP 和非零端口。[原生桥](../entry/src/main/cpp/owner.cpp)在途上限 32 项，单次等待上限 60 ms。注销或重建后丢弃旧回调。[Go 适配](../native/go/owner.go)在进程内把包名和保留标记换成临时标识用于匹配。规则里不能把保留标记当作包名填写。

| 查到的结果 | 新连接如何处理 |
| --- | --- |
| 命中有效对照 | 按顺序匹配来源应用和其他条件，执行代理或拦截。仅勾选 A 不会让 B 自动匹配 |
| `#other` | 系统返回的 UID 不在本次启用的来源集合内，执行普通路由策略，包括已有直连规则 |
| `#self` | 系统确认是 Hiddify 自身的 UID。只有该来源能使用核心给隧道 HTTPS 探测保留的特殊代理规则。其他应用访问相同站点仍按其自身规则处理 |
| `#stale` | 系统命中已选 UID，但对照过期或令牌校验失败。优先拒绝这类新连接，早于共享 DNS 和探测例外。已有连接不会在到期时一律被关闭 |
| 未知来源 | 无法取得 UID、参数不合法、查询异常、队列满或超时。对 VPN 内的 TCP / UDP 跳过普通直连和分片直连，包括默认直连。原有通用拦截或代理规则仍可命中，未命中则走代理。**未知来源不等同于被选中的应用，不能保证命中该应用专属的拦截规则** |

**DNS 仍使用共享策略。** 端口 53 的查询由核心统一接管。来源规则不接受 `dns` 协议，不会把特定应用的域名拦截变成所有应用的 NXDOMAIN。对于实际连接，域名条件需有可识别的域名，核心可从 DNS 映射、TLS、HTTP 或 QUIC 恢复信息。无法识别域名时，仅依赖域名的规则可能不命中。预设解析器的代理保护保留，来源规则可对符合条件的解析器连接执行拦截或指定代理。

**UDP 识别有额外限制。** 按华为接口说明，无完整匹配时系统可能只用本地地址和端口查找 UID。本次 8 个样本无法覆盖端口复用、极短连接、切网、Fake DNS 和高并发下的误判或超时概率。路由试算里手工输入的来源包名也不能验证系统识别率。

### 活动连接的显示与诊断

「活动连接 → 显示应用」默认关闭。开启后再点「检测应用识别率」，会在前 60 条已有记录中筛选本次 VPN 的 TCP、UDP 双栈连接，每类最多取 3 条，检查间隔至少 3 秒。仅显示检查数、识别出包名的数量、仅获取 UID 的数量及查询异常数。未列出的类别没有符合条件的样本。该检查不接受自定义查询端点，不发起额外连接，也不把检查结果写入日志或磁盘。`201` 可能导致只看到 UID。活动连接查询发生在路由之后，不能替代首包实测。

## 复现实机实验

下面使用两套隔离的测试流程。先在仓库根目录的 PowerShell 7 中切到 DevEco 环境，明确选择一台已授权调试的手机。实验使用的独立包名为 `com.sitkinyip.hdyownera`、`com.sitkinyip.hdyownerb` 和 `com.sitkinyip.hdyownervpn`。确认这些包名没有被其他应用占用。主 Hiddify 包不安装测试模块，不卸载、不清数据。每次系统 VPN 授权由设备持有人确认。

### 实验一　比较两个应用的首包 UID

1. 用 [Stage-OwnerPair.ps1](../tools/owner-probe/Stage-OwnerPair.ps1) 生成独立工程。生成脚本本身不安装、不签名。

   ```powershell
   & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
   $device = Read-Host '目标 HDC 设备'
   $clients = @(& .\tools\owner-probe\Stage-OwnerPair.ps1 -ClientsOnly)
   ```

2. 分别在 `$clients[0].Project` 和 `$clients[1].Project` 为两个独立包配置调试签名并执行 `devecocli.cmd build`。将各自 `entry/build/default/outputs/default/entry-default-signed.hap` 安装到指定设备，使用 `hdc.exe -t $device install -r $hap`。检查安装成功后，在本机内存读取两个测试包的 UID。以下命令只保留数值，不输出完整包信息。

   ```powershell
   $ids = @(foreach ($client in $clients) {
       $raw = hdc.exe -t $device shell bm dump -n $client.Bundle | Out-String
       if ($LASTEXITCODE -or !$raw.Contains('{')) { throw '读取测试应用失败' }
       $info = $raw.Substring($raw.IndexOf('{')) | ConvertFrom-Json -AsHashtable
       if ($info.name -cne $client.Bundle -or $info.uid -ne $info.applicationInfo.uid) {
           throw '测试应用身份不一致'
       }
       $info.uid
   })
   $observer = & .\tools\owner-probe\Stage-OwnerPair.ps1 -ObserverOnly -ClientAUid $ids[0] -ClientBUid $ids[1]
   ```

3. 在 `$observer.Project` 单独签名、构建并安装 Owner VPN。预期 UID 只在本机忽略的实验工程和该临时测试包中使用。更换设备、用户或重新安装 A、B 后，应重新生成观察端。不要分享该包、生成的身份文件或原始日志。
4. 保持 Hiddify 和其他 VPN 断开。在 Owner VPN 点「请求测试 VPN 授权」。等 `HdyOwnerPair` 输出 `ready`，依次在 A 和 B 点「发送 4 组本地样本」，每个等到发送结束再切换。观察端只允许这两个应用，只有两个测试目标的主机路由，不设置默认路由和 DNS，不转发。客户端连接超时符合预期。
5. 以观察端的 `uid=ok`、`bundle=error code=201` 和耗时为准。收齐后约 1 秒释放，未收齐时从扩展启动算最多等待 60 秒。检查 `released samples=8`，确认测试网卡和双栈路由均已清理。若没收齐，检查是否出现授权取消、VPN 变化、地址不符或绑定失败。不要放宽路由校验。

### 实验二　用 Hiddify 和本地 SOCKS5 验证实际分流

1. 沿用实验一的两个客户端工程和签名。将 [RouteClient.ets](../tools/owner-probe/device/RouteClient.ets) 复制到各自生成工程的 `entry/src/main/ets/Client.ets`，替换该工程的客户端逻辑。重新构建、同签名覆盖安装 A 和 B，保留主包不变。也可以从 `-ClientsOnly` 新建工程直接做本实验，无需启动独立 Owner VPN。
2. 在电脑单独的终端运行 `node .\tools\owner-probe\LoopbackRelay.cjs`。等它在 `127.0.0.1:39417` 输出 `ready`。确认同一手机上没有同端口的既有转发任务后，用 [HDC 反向端口转发](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/hdc) 连接电脑。只同步两个测试包的对照。

   ```powershell
   hdc.exe -t $device rport tcp:39417 tcp:39417
   & .\tools\Sync-OwnerBindings.ps1 -Device $device -TestPair
   ```

3. 记录原设置。测试期间使用单独的本地 SOCKS5 节点 `127.0.0.1:39417`，启用 IPv6，使用标准双栈默认路由，关闭额外排除网段。分应用设为「仅代理」，只选 A 和 B。Hiddify 自动加入自身用于隧道检查。为 A 添加拦截规则、为 B 添加代理规则，其他流量默认走代理。系统 VPN 授权由用户处理。测试服务只接受指定目标和测试正文，普通公网检查不会从该服务收到有效响应。
4. 启动 Hiddify VPN。每次启动后立即在一个客户端发送，轮流测试。等待断开后再测下一个。两个客户端都校验 `vpn-tun`、`172.19.0.1/30`、`fdfe:dcba:9876::1/64` 和两条默认路由，再绑定网络句柄和源地址。它们只向 `192.0.2.174`、`2001:db8:1234:5678:9abc:def0:aaaa:2222` 的 TCP 和 UDP 端口 45080 发送 `HdyA` 或 `HdyB`。电脑端[测试服务](../tools/owner-probe/LoopbackRelay.cjs)不会连接请求中的目标，只在本地校验 TCP 正文、回复三个字节 `ACK` 并结束写入。UDP 关联的目标是手机上的 `127.0.0.1:39419`。客户端仅在本次测试期间监听，要求报头、地址、端口和测试正文全部匹配才回包。
5. 比较 `HdyRoutePair` 和电脑端按 A、B 及地址族输出的 `relayed`。通过的 TCP 连接应同时有 `relayed` 和 `ack`。UDP 要看到 `udp associate` 及客户端对应地址族的 `ack`。被拦截的一侧不能出现 `relayed`。仅有超时、客户端未启动或 VPN 校验失败都不足以证明拦截。交换被拦截的应用后重测，保持目标、端口和出口不变。
6. 结束后断开 Hiddify，移除临时规则、节点并恢复原设置和选择。如已有日常来源对照，按原包名重新同步，否则运行 `& .\tools\Sync-OwnerBindings.ps1 -Device $device -Clear` 后打开一次来源选择器。停止 Node 服务，用 `hdc.exe -t $device fport rm tcp:39417 tcp:39417` 仅移除本次创建的转发。复核 `vpn-tun`、IPv4 和 IPv6 路由、监听端口均已释放。仅卸载本轮新装的独立测试包。

### 不连接设备的回归

以下测试只使用模拟接口、合成数据和独立临时工程。覆盖传输范围、对照过期、旧回调、权限撤销、首包去重、报文筛选和日志脱敏。不能代替真机联网。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
& .\tools\Test-OwnerBindings.ps1
node .\tools\Test-OwnerBindings.cjs
node .\tools\Test-SourceRules.cjs
node .\tools\Test-Diagnostics.cjs
& .\tools\owner-probe\Test-OwnerPairStage.ps1
node .\tools\owner-probe\Test-OwnerPair.cjs
```

## 模拟器检查

API 26 模拟器上还保留两个单包实验。它们都是无签名工程，不安装到真机，也不访问 Hiddify 的订阅。用下列任一生成脚本取得工程路径后，在该路径运行 `ohpm install` 和 `devecocli.cmd build`。只向明确选择的模拟器安装 `entry/build/default/outputs/default/entry-default-unsigned.hap`，启动 `EntryAbility`。

| 生成脚本 | 场景及结果 |
| --- | --- |
| [Stage-OwnerProbe.ps1](../tools/owner-probe/Stage-OwnerProbe.ps1) | `com.example.hdyownerprobe` 仅声明 VPN 扩展，未启动 VPN。在 IPv4、IPv6 回环地址上分别查询已连接的 TCP、发送前与发送后的 UDP，6 次均得到 `2100301`。该错误表示当前进程不具备要求的 VPN 身份 |
| [Stage-OwnerVpnProbe.ps1](../tools/owner-probe/Stage-OwnerVpnProbe.ps1) | `com.example.hdyownerprobevpn` 验证自身流量。已在折叠屏模拟器验证入口并通过[模拟接口测试](../tools/owner-probe/Test-OwnerVpn.cjs)，未在模拟器确认系统 VPN 授权或实发首包 |

要复现第二项，先断开模拟器所有物理网络。只有确认离线时才请求 VPN 授权。应用要求系统网络列表为空，随后只允许本包通过两条测试主机路由。看到 `HdyOwnerVpn` 的 `ready` 后，点「发送 4 组本地样本」。若授权后系统丢失启动参数并报告 `manual-offline-start-required`，在测试页停止后重新发起。收齐样本约 1 秒后自动结束，最长等待 45 秒。确认 `released samples=4`、网卡和路由清理后再恢复网络。这个实验不能替代两个独立来源应用的实测。
