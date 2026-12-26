#requires -Version 7.0
# Build the local debug app, install in place, then sync only to this target.
[CmdletBinding()]
param(
    [string]$Device,
    [string]$IconDirectory,
    [switch]$SkipBuild,
    [switch]$SkipCatalog,
    [switch]$NoIcons,
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
if ($IconDirectory -and $SkipCatalog) { throw '指定图标目录时不能跳过清单同步。' }
if ($IconDirectory -and $NoIcons) { throw '已跳过图标同步，不能再指定图标目录。' }
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..").Path
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1"
. "$PSScriptRoot\RoutingDevice.ps1"
$bundle = 'com.sitkinyip.hiddify'
$hap = Join-Path $root 'entry/build/default/outputs/default/entry-default-signed.hap'
$Device = Resolve-RoutingDevice -Device $Device
Assert-HiddifyIdle -Device $Device

function Test-HiddifyPackage([string]$File) {
    if (!(Test-Path -LiteralPath $File -PathType Leaf)) {
        throw '未找到 entry-default-signed.hap，请先用 DevEco Studio 配置本机调试签名并构建。'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($File)
    try {
        if ($zip.Entries.FullName -match '(?i)(^|/)(\.routing-icons|routing-icons)/') {
            throw '安装包中包含个人图标目录，请清理旧产物并重新构建。'
        }
        $manifest = $zip.GetEntry('module.json')
        if (!$manifest -or $manifest.Length -gt 1MB) { throw '无法验证 HAP 清单。' }
        $reader = [IO.StreamReader]::new($manifest.Open())
        try { $cfg = ConvertFrom-Json -InputObject $reader.ReadToEnd() }
        finally { $reader.Dispose() }
        if ($cfg.app.bundleName -cne $bundle -or $cfg.module.name -cne 'entry' -or
            $cfg.app.debug -isnot [bool] -or !$cfg.app.debug) {
            throw '仅支持本项目的 entry 调试包。'
        }
    } finally { $zip.Dispose() }
}

function Get-RoutingReceipts([string]$AppPid) {
    # Keep only import receipts in memory. Include the timestamp and process
    # fields in comparisons, and never print or persist the original logs.
    $query = if ($AppPid) { "hilog -x -P $AppPid -T HdyCatalog" } else { 'hilog -x -T HdyCatalog' }
    $lines = @(hdc.exe -t $Device shell $query 2>&1)
    if ($LASTEXITCODE -or $lines -match '\[Fail\]') { throw '无法检查清单导入回执，请检查调试连接。' }
    foreach ($line in $lines) {
        if ($line -cmatch '/HdyCatalog:\s*import (ok|failed)\s*$') { $line.Trim() }
    }
}

function Wait-RoutingImport([string[]]$Baseline) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $appPid = (hdc.exe -t $Device shell "pidof $bundle" 2>&1 | Out-String).Trim()
        if (!$LASTEXITCODE -and $appPid -match '^[1-9][0-9]*$') {
            $status = @(Get-RoutingReceipts -AppPid $appPid | Where-Object { $_ -cnotin $Baseline })
            if ($status.Count) {
                if ($status[-1].EndsWith('import ok')) {
                    Write-Host '已确认应用清单导入成功。'
                    return
                }
                throw '手机未能导入清单。请检查设备存储空间，再运行清单同步脚本。'
            }
        }
        Start-Sleep -Milliseconds 400
    } while ($timer.Elapsed.TotalSeconds -lt 12)
    throw '安装和传输已完成，未收到导入回执。请在分应用路由页核对清单。'
}

if (!$SkipBuild) {
    Push-Location -LiteralPath $root
    try {
        if (!(Test-Path -LiteralPath "$root\build-profile.json5" -PathType Leaf)) {
            throw '缺少 build-profile.json5，请先按 README 准备 SDK、核心和调试签名。'
        }
        $latest = Get-ChildItem -LiteralPath "$root\native\go" -Filter '*.go' -File |
            Where-Object Name -NotLike '*_test.go' | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        foreach ($abi in 'arm64-v8a', 'x86_64') {
            $lib = Get-Item -LiteralPath "$root\entry\libs\$abi\libhdygo.so" -ErrorAction SilentlyContinue
            if (!$lib -or $lib.LastWriteTimeUtc -lt $latest.LastWriteTimeUtc) {
                Write-Host '正在构建 Go 核心…'
                & "$PSScriptRoot\Build-Core.ps1"
                break
            }
        }
        if (!(Test-Path -LiteralPath "$root\entry\oh_modules\libhiddify.so")) {
            ohpm.bat install --all
            if ($LASTEXITCODE) { throw 'ohpm 安装依赖失败。' }
        }
        Write-Host '正在构建调试包…'
        $oldStamp = (Get-Item -LiteralPath $hap -ErrorAction SilentlyContinue).LastWriteTimeUtc
        $log = @(devecocli.cmd build 2>&1)
        if ($LASTEXITCODE -or !($log -match 'BUILD SUCCESSFUL')) {
            $log | Select-Object -Last 20 | Write-Host
            throw '构建失败，未安装旧包。'
        }
        if ($oldStamp -and (Get-Item -LiteralPath $hap -ErrorAction SilentlyContinue).LastWriteTimeUtc -eq $oldStamp -and
            !($log -match 'UP-TO-DATE.*@SignHap')) {
            throw '未生成新的签名包，请检查调试签名配置。'
        }
    } finally { Pop-Location }
    # Recheck the same target after a long build. Never switch devices on reconnect.
    $Device = Resolve-RoutingDevice -Device $Device
    Assert-HiddifyIdle -Device $Device
}
Test-HiddifyPackage $hap
# The new app PID is not known yet and may be reused from an earlier run.
if (!$SkipCatalog -and !$NoLaunch) { $baseline = @(Get-RoutingReceipts) }
Write-Host '正在覆盖安装 Hiddify，保留已有配置…'
$result = hdc.exe -t $Device install -r $hap 2>&1 | Out-String
if ($LASTEXITCODE -or $result -notmatch 'install bundle successfully' -or $result -match 'msg:error|\[Fail\]') {
    $code = [regex]::Match($result, 'code:\s*\d+').Value
    throw "安装失败 $code。请检查设备授权和调试签名。未卸载应用。"
}
if (!$SkipCatalog) {
    Write-Host '正在从同一设备同步应用清单到 Hiddify 私有目录…'
    try {
        & "$PSScriptRoot\Sync-RoutingApps.ps1" -Device $Device -IconDirectory $IconDirectory -NoIcons:$NoIcons
    } catch {
        throw "安装已完成，清单同步失败。可单独重试 tools\Sync-RoutingApps.ps1。$($_.Exception.Message)"
    }
}
if (!$NoLaunch) {
    $result = hdc.exe -t $Device shell aa start -a EntryAbility -b $bundle 2>&1 | Out-String
    if ($LASTEXITCODE -or $result -notmatch 'start ability successfully') {
        throw '已安装，但启动失败。请检查设备解锁状态。'
    }
    if (!$SkipCatalog) { Wait-RoutingImport -Baseline $baseline }
} elseif (!$SkipCatalog) {
    Write-Host '下次启动应用时将导入清单。'
}
Write-Host '安装完成。'
