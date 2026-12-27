# Hiddify Core 离线探针

在 Windows x64 仓库根目录用 PowerShell 7 运行。依赖 Git、Go 和 DevEco Studio。以独立 `pwsh` 进程运行脚本，工具链环境变量随该进程退出。首次构建需要下载 Go 模块。请保留 `go.mod`、`go.sum`、各级 Git 子模块和原始构建标签。

## 取得基线

这里的探针保留上游原始标签。应用构建和 Windows 回环另加 `with_openvpn,with_sstp`，并通过 [Core-Overlay.ps1](../Core-Overlay.ps1) 接入日志、规则组和其他适配代码。WireGuard 客户端使用上游 ClientBind，由进程的拨号器创建 UDP 套接字，不依赖 Linux 路由监听。改动后须另跑 [Test-Loopback.ps1](../../native/test/Test-Loopback.ps1) 并在真机确认端点收包。探针成功仅验证动态库可以加载和调用。

本机已经准备好源码。新工作区缺少发布版 Core 时执行以下命令。

```powershell
git clone --branch v6.2.1 --depth 1 --recurse-submodules --shallow-submodules --jobs 6 https://github.com/hiddify/hiddify-core.git .\upstream\hiddify-core-v6.2.1
git -C .\upstream\hiddify-core-v6.2.1 rev-parse HEAD
git -C .\upstream\hiddify-core-v6.2.1 submodule status --recursive
```

预期提交为 `bb574df75ae6f703420e1748657eecc2e9fff9ce`。子模块状态不应有 `-`、`+` 或 `U` 前缀。如果下载被中断，在对应 Core 目录执行 `git submodule update --init --recursive --depth 1 --jobs 6`。

## 主机对照和标准 Go

应用构建和 Windows 回环测试通过 [Core-Overlay.ps1](../Core-Overlay.ps1) 将[服务检测](../../native/overlay/metadata_hcore.go)、[路由试算](../../native/overlay/route_hcore.go)、[网络检查](../../native/overlay/network_hcore.go)映射到锁定版本的 hcore 包，并在 monitoring 包中接入 [Keep Top](../../native/overlay/keeptop_monitoring.go)。无需修改上游检出目录或启动控制面板。切换核心版本时需复查这些入口、流量管理器与回环测试。

```powershell
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Core.ps1 -Target host
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Core.ps1 -Target arm64
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Core.ps1 -Target amd64
```

主机预期返回 `HostProbe=42`。其他两条命令仅交叉编译，检查 C 导出、Go 服务符号、依赖和 TLS 重定位。默认 Go 目录为 `%LOCALAPPDATA%\HarmonyOS\Hiddify\go`，可用 `-GoRoot` 指定。用 `-Core .\upstream\hiddify-core` 测试已拉取的开发主线。

## OpenHarmony 社区工具链对照

社区 [go-patch v1.27.3](https://github.com/openharmony-command-package/go-patch/tree/v1.27.3) 仅作实验。本机已从源码构建在 `.research/go1273-src`，不修改系统 PATH。新工作区若要重建，先审阅补丁，在空目录中依次执行。上游标签的提交和补丁校验值固定如下。

```powershell
git -c core.autocrlf=false clone --depth 1 --branch go1.27.3 https://github.com/golang/go.git .\.research\go1273-src
git clone --depth 1 --branch v1.27.3 https://github.com/openharmony-command-package/go-patch.git .\.research\go-patch
if ((git -C .\.research\go1273-src rev-parse HEAD) -ne '2aae1000ea1d4b28923b96db28acf4e3b99d6aff') { throw 'Unexpected Go commit' }
$patch = (Resolve-Path .\.research\go-patch\patch\go-ohos-1.27.3.patch).Path
if ((Get-FileHash $patch).Hash -ne 'cb9c9199b60e78fcb052526b86dcb657c11b07e4dbd3d13b757ddfa583cb8d69') { throw 'Unexpected patch' }
git -C .\.research\go1273-src apply --whitespace=nowarn $patch
if ($LASTEXITCODE) { throw 'Patch failed' }
$env:GOROOT_BOOTSTRAP = "$env:LOCALAPPDATA\HarmonyOS\Hiddify\go"
Push-Location .\.research\go1273-src\src
try { .\make.bat } finally { Pop-Location }
```

使用相同的 `CORE_TAGS` 和鸿蒙 NDK，对比 `GOOS=openharmony` 的产物。禁用 Go 自动切换版本。补丁基于 1.27.3，仅用于这份发布版，不满足开发主线的 1.27.5 要求。

```powershell
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Core.ps1 -Target arm64 -OpenHarmony -GoRoot .\.research\go1273-src
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Core.ps1 -Target amd64 -OpenHarmony -GoRoot .\.research\go1273-src
```

## 结果判读

产物位于 `.research/probe/<Core 提交前 12 位>/<GOOS>-<GOARCH>/`。每个目录包括 `libcoreprobe.so`、C 头文件和 [load](load.c)。保留符号用于验证，文件大小不代表发布体积。仅在匹配架构、允许执行的调试环境中运行 `load <库的绝对路径>`。加载器以 `RTLD_NOW` 解析依赖，查找 `ProbeCore` 并调用。成功时输出 `ProbeCore=42`，进程退出码为 0。

每次独立启动加载器，避免在同一进程装卸多份 Go 运行时。退出码 2、3、4、5、6 分别代表参数、加载、查符号、探针返回值、线程操作异常。返回值 1、2、3 分别对应服务入口、配置读取、格式化失败。设备 shell、签名 HAP 内 Node-API 调用和真机 VPN 是三个独立的验证步骤，见[技术方案](../../docs/harmonyos-port.md)。

## 在本地手机模拟器复测

先构建发布版 `amd64` 的两个实验组。下例使用本机已安装镜像的模拟器。首次开机如 CLI 提示超时，等 `emulator list` 显示本机串号后再执行测试。脚本只对选中的本机 x86_64 模拟器传送两个文件，在随机临时目录运行，用完清理。

```powershell
& .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
devecocli.cmd emulator start "Mate 90 Pro"
devecocli.cmd emulator list
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Emulator.ps1 -Emulator "Mate 90 Pro"
pwsh -NoProfile -File .\tools\go-ohos-probe\Test-Emulator.ps1 -Emulator "Mate 90 Pro" -Toolchain linux
devecocli.cmd emulator stop "Mate 90 Pro"
```

默认的补丁组应输出 `ProbeCore=42` 和 `Concurrent calls passed: 20/20`。标准 Go 的 `linux` 对照组在当前镜像上因静态 TLS 加载失败，加载器退出码为 3，复测脚本相应返回非零。实际报错或结果变化时重新核对工具链与系统镜像。
