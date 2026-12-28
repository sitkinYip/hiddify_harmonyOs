# 在手机上安装 Hiddify v0.1.2

[下载未签名 HAP](https://github.com/sitkinYip/hiddify_harmonyOs/releases/download/v0.1.2/Hiddify-HarmonyOS-v0.1.2-arm64-v8a-unsigned.hap) · [全部附件](https://github.com/sitkinYip/hiddify_harmonyOs/releases/tag/v0.1.2) · [在线安装指南](https://github.com/sitkinYip/hiddify_harmonyOs/blob/main/docs/installation.md)

本版适用于 **ARM64 手机，HarmonyOS API 26 起**。HAP 下载约 38.6 MB。安装时系统会解压原生库，请预留足够空间。下载页面的源码包只供开发使用。下载的 HAP 需要先签名，直接在手机上点开无法安装。应用包名是 `com.sitkinyip.hiddify`，桌面名称为「Hiddify」。

**已经装过？** 请先确认能找回订阅链接和手动添加的节点。用原来的签名覆盖安装。遇到签名冲突时先停下，卸载可能让本地加密数据无法恢复。

如需核对旧版本，见 [v0.1.1 安装指南和校验值](https://github.com/sitkinYip/hiddify_harmonyOs/blob/be02541393ef5801dcbe6c3471e52affbabc03a1/docs/installation.md)。

## 选择安装方式

- **希望用图形界面**，可以了解[小白调试助手](#小白调试助手)。这是第三方工具，使用前请确认自己接受它的账号和证书处理方式。
- **已有个人调试证书和 Profile**，按下文给下载的 HAP 签名。无需编译 Go 核心。
- **没有签名材料**，可以从[本版源码](https://github.com/sitkinYip/hiddify_harmonyOs/tree/v0.1.2#从源码构建)构建。按[开发环境说明](https://github.com/sitkinYip/hiddify_harmonyOs/blob/v0.1.2/docs/development.md#准备构建环境)准备工具链和核心。用 DevEco Studio 打开工程，连接手机，在 File → Project Structure → Project → Signing Configs 选择 default，启用自动签名，按提示登录华为开发者账号，选择目标设备后运行 entry。自动签名针对工程生效。

## 小白调试助手

[小白调试助手（Auto-Installer）](https://github.com/likuai2010/auto-installer)是社区开发的图形化签名和安装工具。作者提供 Windows 和 macOS 版本。首次安装建议在电脑上操作。

1. 从本项目发布页下载文件名以 `-unsigned.hap` 结尾的附件，按下文[核对文件](#1-核对文件)。无需解压 HAP。
2. 从[助手作者的发布页](https://github.com/likuai2010/auto-installer/releases)选择与电脑系统匹配的压缩包。助手自己的 `.hap` 是手机端工具。
3. 在手机上打开开发者模式和 USB 调试，连接自己的电脑并确认信任。打开助手，核对目标设备。选择本地 HAP，按提示为这台手机配置个人调试签名，再安装。只有已签名的包才适合直接安装。
4. 若无法取得匹配的签名、出现证书冲突或要求先卸载，停止操作。可以改用下文的 DevEco Studio 方式。安装完成后可关闭 USB 调试。

作者在 [3.1 版说明](https://github.com/likuai2010/auto-installer/releases/tag/3.1.0)中提到会保留登录状态，并创建账号和备份文件。请勿使用公用电脑、分享这些文件或把签名材料发给代签服务。本文按作者公开说明整理，尚未用该工具实测本项目的安装与续签。

## 给下载的 HAP 签名

以下步骤适用于 Windows、PowerShell 7 和 [DevEco Studio](https://developer.huawei.com/consumer/cn/download/) 26.0.1，SDK 需包含 API 26 工具链。

### 1. 核对文件

在一个本机专用文件夹里放好 HAP，在该文件夹打开 PowerShell。以下命令在同一个窗口执行。

```powershell
$unsigned = '.\Hiddify-HarmonyOS-v0.1.2-arm64-v8a-unsigned.hap'
$expected = '1229aeed3c9319285e3bbe28a2d9b2570805cd8fde9461b469194c68bbaa2a24'
if ((Get-FileHash -LiteralPath $unsigned -Algorithm SHA256).Hash -ne $expected) {
    throw '校验失败，请从本项目的 GitHub 发布页重新下载'
}
```

这串 SHA-256 只适用于 v0.1.2 的原始未签名包。签名后文件会变化。

### 2. 准备个人签名材料

根据华为的[手动签名指南](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-signing-manual/)准备以下文件。示例用副本，原件请妥善备份。

| 放在 HAP 旁的文件 | 用途 |
| --- | --- |
| `debug.p12` | 自己创建的密钥库，需要知道密钥别名和密码 |
| `debug.cer` | 用该密钥申请的[调试证书](https://developer.huawei.com/consumer/cn/doc/app/agc-help-debug-cert-0000002283256797) |
| `debug.p7b` | [调试 Profile](https://developer.huawei.com/consumer/cn/doc/app/agc-help-debug-profile-0000002248181278)，要匹配本包、该证书和这台手机的 UDID |

拿不到匹配的 Profile 时，请改用上面的源码自动签名。不要上传密钥库、密码、Profile 或签名后的个人安装包。

### 3. 签名并验签

把前两行改成实际的 DevEco Studio 安装目录和密钥别名。按提示分别输入密钥库密码和密钥密码，输入时屏幕不回显。

```powershell
$studio = 'C:\Program Files\Huawei\DevEco Studio'
$keyAlias = '替换成自己的密钥别名'
$java = Join-Path $studio 'jbr\bin\java.exe'
$tools = Join-Path $studio 'sdk\default\openharmony\toolchains'
$jar = Join-Path $tools 'lib\hap-sign-tool.jar'
$hdc = Join-Path $tools 'hdc.exe'
$signed = '.\Hiddify-HarmonyOS-v0.1.2-signed.hap'

$signArgs = @(
    'sign-app', '-mode', 'localSign', '-keyAlias', $keyAlias,
    '-appCertFile', '.\debug.cer', '-profileFile', '.\debug.p7b',
    '-inFile', $unsigned, '-signAlg', 'SHA256withECDSA',
    '-keystoreFile', '.\debug.p12', '-outFile', $signed,
    '-signCode', '1', '-compatibleVersion', '26', '-pwdInputMode', '1'
)
& $java -jar $jar @signArgs
if ($LASTEXITCODE -ne 0) { throw '签名失败，请核对密钥、证书和 Profile' }
& $java -jar $jar verify-app -inFile $signed -outCertChain .\check.cer -outProfile .\check.p7b
if ($LASTEXITCODE -ne 0) { throw '验签失败，请勿安装' }
```

看到 `verify-app success` 再继续。验签只检查包的签名，安装时手机还会检查证书、设备和系统版本。验签生成的 `check.cer` 和 `check.p7b` 也请留在本机。

### 4. 安装到指定手机

打开手机的开发者模式和 USB 调试，用数据线连接电脑，解锁后确认信任这台电脑。运行以下命令列出设备。

```powershell
& $hdc list targets
```

仅在列表中能识别自己的手机时继续。把下面的占位文字替换成该行设备标识。

```powershell
$device = '替换为目标设备标识'
& $hdc -t $device install -r $signed
```

看到 `success` 后打开 Hiddify。若提示设备未授权，检查 Profile 中的设备和有效期。若提示签名不一致，找回原密钥和证书后再试。安装后可以关闭 USB 调试。

## 第一次连接

在首页点「＋」导入可信的订阅或节点，点连接并确认系统 VPN 授权。项目不提供订阅。默认情况下，连接会接管手机流量。返回桌面可以保持连接，从最近任务划掉 Hiddify 会断开。详见[首次连接与分应用设置](https://github.com/sitkinYip/hiddify_harmonyOs#第一次连接)。

真机验证使用同一份 ARM64 发布构建，由开发者在本地签名后覆盖安装。不同账号、证书和设备的安装结果以系统校验为准。
