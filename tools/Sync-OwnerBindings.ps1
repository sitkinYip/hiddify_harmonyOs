#requires -Version 7.0
# Send only identities read on this device. No file, UID or token input.
# This never reads or replaces the app-name/icon catalog or the VPN settings.
[CmdletBinding(DefaultParameterSetName = 'Selected')]
param(
    [Parameter(Mandatory)][string]$Device,
    [Parameter(Mandatory, ParameterSetName = 'Selected')][string[]]$BundleName,
    [Parameter(Mandatory, ParameterSetName = 'Pair')][switch]$TestPair,
    [Parameter(Mandatory, ParameterSetName = 'Empty')][switch]$Clear
)

$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1"
. "$PSScriptRoot\RoutingDevice.ps1"
$Device = Resolve-RoutingDevice -Device $Device
$bundle = 'com.sitkinyip.hiddify'
if ($TestPair) {
    $BundleName = @('com.sitkinyip.hdyownera', 'com.sitkinyip.hdyownerb')
} elseif ($Clear) {
    $BundleName = @()
} elseif (!$BundleName.Count -or $BundleName.Count -gt 256) {
    throw '请指定 1 至 256 个来源应用包名。'
}

$names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($name in $BundleName) {
    if (!$name -or $name.Length -gt 128 -or $name -cnotmatch '\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+\z' -or
        $name -eq $bundle -or !$names.Add($name)) {
        throw '来源应用包名无效、重复或包含 Hiddify。'
    }
}

function Get-OwnerIdentity([string]$Name) {
    $raw = hdc.exe -t $Device shell bm dump -n $Name 2>$null | Out-String
    if ($LASTEXITCODE -or !$raw.Contains('{')) { throw '读取来源应用失败，请检查应用是否已安装。' }
    try {
        $info = ConvertFrom-Json -InputObject $raw.Substring($raw.IndexOf('{')) -AsHashtable -ErrorAction Stop
    } catch { throw '无法解析应用身份。' }
    $app = $info.applicationInfo
    if ($info.name -cne $Name -or $app.name -cne $Name -or
        $info.uid -isnot [long] -or $app.uid -isnot [long] -or $app.uid -ne $info.uid -or
        $info.uid -le 0 -or $info.uid -gt [int]::MaxValue -or
        $app.accessTokenId -isnot [long] -or $app.accessTokenId -le 0 -or $app.accessTokenId -gt [uint32]::MaxValue) {
        throw '系统未返回一致的应用身份。'
    }
    [ordered]@{ bundleName = $Name; uid = $info.uid; accessTokenId = $app.accessTokenId }
}

$uids = [Collections.Generic.HashSet[long]]::new()
$tokens = [Collections.Generic.HashSet[long]]::new()
$self = Get-OwnerIdentity $bundle
[void]$uids.Add($self.uid)
[void]$tokens.Add($self.accessTokenId)
$bindings = @(foreach ($name in $BundleName) {
    $item = Get-OwnerIdentity $name
    if (!$uids.Add($item.uid) -or !$tokens.Add($item.accessTokenId)) {
        throw '多个应用使用了相同身份，取消同步。'
    }
    $item
})

# The target's own clock defines the validity window. Only the app publishes
# a complete .pending file after validation, including a deliberate clear.
$timestamp = (hdc.exe -t $Device shell 'date +%s%3N' | Out-String).Trim()
if ($LASTEXITCODE -or $timestamp -cnotmatch '\A[1-9][0-9]{12}\z') { throw '无法获取设备时间。' }
$snapshot = [ordered]@{
    version = 1
    issuedAt = [long]$timestamp
    selfUid = $self.uid
    selfTokenId = $self.accessTokenId
    bindings = $bindings
}
$file = "hdy-owner-$timestamp-$([guid]::NewGuid().ToString('N')).pending"
$dest = "data/storage/el2/base/haps/entry/files/$file"
$path = Join-Path ([IO.Path]::GetTempPath()) $file
try {
    $payload = ConvertTo-Json -InputObject $snapshot -Compress -Depth 4
    [IO.File]::WriteAllText($path, $payload, [Text.UTF8Encoding]::new($false))
    $sent = hdc.exe -t $Device file send -b $bundle $path $dest 2>&1 | Out-String
    if ($LASTEXITCODE -or $sent -notmatch 'FileTransfer finish') { throw '无法传送来源应用对照。' }
    if ($Clear) {
        '已传送空对照。断开后重新连接生效。'
    } else {
        "已传送 $($bindings.Count) 个来源应用的本机对照，有效期 24 小时。重装应用后请重新同步。"
    }
} finally {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}
