# 节点旗帜

[NodeRegion.ets](../entry/src/main/ets/components/NodeRegion.ets) 在本地读取订阅中的节点名。带方向的中转名称只看最后一段，例如 `HK → JP` 显示日本旗帜。先识别有效旗帜表情，再查常见国家、地区和城市名称，最后查独立的地区码。同一层级有多个相互冲突的地区或无法识别时保留原名，使用默认图形。显示名称会去掉与配图重复的旗帜表情。

默认使用名称提示，原始节点名继续用于选择、测速、连接和保存。点旗帜或长按节点可查看详情。连接后手动[检测出口](proxy.md#连接健康和活动连接)才会查询实际位置。国旗本身不触发查询。

节点页的排序菜单中有「国旗显示」。按 [v6.2.1 的旗帜规则](https://github.com/hiddify/hiddify-app/blob/v6.2.1/lib/features/proxy/model/proxy_entity.dart)，服务器和出口都有实测地区且不同，才能显示双旗。气泡模式下大旗表示出口，小旗表示服务器。对角模式左上是服务器，右下是出口。还可只显示服务器或出口地区。查不到地区时保留名称提示，不能据此判断出口。

样式保存在本机。首页和节点列表在当前会话最多缓存 64 个节点的地区码，切网或断开后清空。受保护配置隐藏服务器信息。

## 素材

[本地旗帜目录](../entry/src/main/resources/rawfile/node-flags) 包含 249 份以 ISO 3166-1 两字母代码命名的 SVG。素材来自 [HatScripts/circle-flags](https://github.com/HatScripts/circle-flags/tree/0f94d537e974943ed747e05f9f2c97b4320f85b4/flags)，遵循 [MIT 许可](../entry/src/main/resources/rawfile/node-flags/LICENSE.txt)。许可文本随包分发。

从上游归档提取小写两字母文件，展开符号链接，移除外层圆形蒙版，保留正方形视口和旗面。由 ArkUI 在图标边缘裁圆。更新资源时需同步校验 `NodeRegion.ets` 的地区码集合。

## 本地验证

在 PowerShell 进入项目根目录运行以下命令，测试仅使用虚构节点名。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
node .\tools\Test-NodeRegion.cjs
node .\tools\Test-NodeDiagnostics.cjs
```
