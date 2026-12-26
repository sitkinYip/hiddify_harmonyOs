#requires -Version 7.0
# Explicitly prepare a local, device-bound collection. No pictures are sent here.
[CmdletBinding()]
param([string]$Device)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\RoutingDevice.ps1"
$node = (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1"
$Device = Resolve-RoutingDevice -Device $Device
$key = Get-RoutingDeviceKey $Device
if (!$key) { throw '个人图标仅支持通过 USB 绑定手机。' }

$private = Join-Path $PSScriptRoot '..\.routing-icons'
$source = Join-Path $private 'svg'
$output = Join-Path $private 'png'
$binding = Join-Path $private 'device.sha256'
if (!(Test-Path -LiteralPath $source -PathType Container)) { throw '请将个人 SVG 放入 .routing-icons/svg。' }
foreach ($path in $private, $source, $output, $binding, (Join-Path $output 'kinds')) {
    if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '个人图标目录和设备绑定文件不支持链接。'
    }
}
if (!(Test-Path -LiteralPath "$PSScriptRoot\routing-icons\node_modules\sharp")) {
    throw '请先运行 npm.cmd ci --prefix tools/routing-icons --ignore-scripts --no-audit --no-fund。'
}
# Do not leave a partially regenerated set enabled for a previously paired phone.
if (Test-Path -LiteralPath $binding) { [IO.File]::WriteAllText($binding, '') }
& $node "$PSScriptRoot\routing-icons\render.cjs" $source $output
if ($LASTEXITCODE) { throw '个人图标生成失败，未启用自动同步。' }
[IO.File]::WriteAllText($binding, $key, [Text.UTF8Encoding]::new($false))
'已为这台 USB 调试机启用个人图标。下次同步应用清单时生效。'
