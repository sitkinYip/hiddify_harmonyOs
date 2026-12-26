# 分应用路由图标

手机上的彩色图标只在本机转换。原始清单、屏幕截图、裁片、重绘 SVG 及导出的 PNG 都不要提交到 Git。

在仓库根目录使用 Node.js 20.9 或以上版本。首次安装锁定的依赖后，转换和测试均可离线运行。

```powershell
npm.cmd ci --prefix tools/routing-icons --ignore-scripts --no-audit --no-fund
npm.cmd test --prefix tools/routing-icons
node tools/routing-icons/trace.cjs .research/icon-crops .research/icon-preview
node tools/routing-icons/render.cjs .research/icon-preview .research/icon-png
```

1. 将允许使用的图标单独裁成 24 到 512 像素的正方形 PNG，放入 `.research/icon-crops`。文件名为 `<完整包名>.png`，保留原始大小写。若参考系统设置的图标，只取图标区域，核对对应包名。同名应用要分别确认。
2. `trace.cjs` 在 162 像素网格上重绘圆角和路径，比较各方案在 40 像素下的显示误差，目标大小为 12 KiB 以内。复杂图案可能更大。检查轮廓、文字和颜色后，只保留核对过的 SVG。
3. `render.cjs` 读取顶层的 `<完整包名>.svg` 和 `kinds/<小写英文字母>.svg`，按相同目录结构导出索引 PNG，保留透明圆角。优先输出 96 像素，复杂图案会降低分辨率或颜色数量，每张最多 3300 字节。输入须使用基本形状、路径或 SVG 内定义的渐变。外链、脚本、嵌入图片和样式表会被拒绝。

每次使用空的输出目录。工具会覆盖同名文件，转换失败或缺少输入时会保留已有文件。输入为空、有文件被拒绝或读写失败时返回非零退出码。

两个工具只报告汇总数据。`trace.cjs` 的 `maeOver15` 表示 RGB 通道平均绝对误差超过 15 的图标数量，建议逐一复查。误差超过 40 或裁片空白时不会生成 SVG。`render.cjs` 的 `base64Bytes` 只统计输出图片编码后的字节数。清单还有名称、包名和 JSON 开销，分类图标在多个应用中使用时会重复计入。
