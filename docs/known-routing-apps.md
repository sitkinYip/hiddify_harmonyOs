# 分应用路由的离线名称表

未同步手机清单时，可以用应用名或别名查找包名。例如，「赴星之约」和「Starward」都对应 `com.sitkin.starward`。同名应用可能有不同包名，选用前请核对包名。找不到目标时，可以直接填写完整的 HarmonyOS 包名。

[KnownApps.ets](../entry/src/main/ets/settings/KnownApps.ets) 随应用发布，不读取设备清单。匹配成功只表示表中有该名称，无法据此判断手机是否安装了对应应用。

## 数据来源

| 范围 | 数量 | 核对依据 |
| --- | ---: | --- |
| 第三方应用 | 54 | 华为[三方图标](https://developer.huawei.com/consumer/cn/doc/content/icons_designguide_scope_thirdicons-0000002771946006)中的应用名称和应用包名 |
| 华为应用 | 12 | 华为[系统图标](https://developer.huawei.com/consumer/cn/doc/content/icons_designguide_scope_sysicons-0000002801345791/)和[华为鸿蒙应用包名列表](https://developer.huawei.com/consumer/cn/doc/content/themes-engine-next-base-intentcommand-0000002471235064/)中包名一致的常用联网应用 |
| 赴星之约 | 1 | Starward_hos 的[应用配置](https://github.com/sitkinYip/Starward_hos/blob/8e660469b7b384f663f8729ad30bc8d1bb728991/AppScope/app.json5)及[名称资源](https://github.com/sitkinYip/Starward_hos/blob/8e660469b7b384f663f8729ad30bc8d1bb728991/AppScope/resources/base/element/string.json) |

别名由项目维护，方便按简称、英文名或繁体名称查找。新增条目时，请核对发布方公开的 HarmonyOS 包名，保留原始大小写和下划线。两份资料给出不同包名时，先核实对应的版本和发行渠道。
