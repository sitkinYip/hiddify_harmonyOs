# Run on a trusted host connected to your own debug device. Only bundle names,
# labels and matching local PNGs go to this app's private cache. The optional
# owner experiment is a separate, short-lived snapshot for explicit packages.
[CmdletBinding()]
param([string]$Device, [string]$IconDirectory, [switch]$NoIcons, [string[]]$OwnerBundleName)

$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1"
. "$PSScriptRoot\RoutingDevice.ps1"
$bundle = 'com.sitkinyip.hiddify'
$dest = 'data/storage/el2/base/haps/entry/cache/hiddify-apps.json'
$Device = Resolve-RoutingDevice -Device $Device

function Read-RoutingIcon([System.IO.FileInfo]$File) {
    if ($File.Length -lt 57 -or $File.Length -gt 128KB -or
        ($File.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    try {
        $bytes = [IO.File]::ReadAllBytes($File.FullName)
        if ($bytes.Length -ne $File.Length -or
            [BitConverter]::ToString($bytes, 0, 16) -cne '89-50-4E-47-0D-0A-1A-0A-00-00-00-0D-49-48-44-52' -or
            [BitConverter]::ToString($bytes, $bytes.Length - 12) -cne '00-00-00-00-49-45-4E-44-AE-42-60-82') { return }
        foreach ($offset in 16, 20) {
            $size = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes, $offset))
            if ($size -le 0 -or $size -gt 512) { return }
        }
        return [Convert]::ToBase64String($bytes)
    } catch { return }
}

function Get-ServiceIcon([string]$Name) {
    if ($Name -notmatch '^(com\.huawei\.|com\.ohos\.|ohos\.|com\.usb\.right$)') { return }
    switch -Regex ($Name) {
        'auth|account|useriam|identity|credential|fido|password' { return 'identity' }
        'security|privacy|permission|privatespace|guard|shield|secure|cert|applock|dlp|advsec|trusted' { return 'privacy' }
        'location|mapservice|findservice|navigation|satellite' { return 'location' }
        'bluetooth|device|accessory|interconnect|airtouch|onehop|cast|usb|glasses|collaboration|dhardware' { return 'devices' }
        'vpn|network|webcore|connect|skytone' { return 'network' }
        'call|simcard|telephony|cellbroadcast|communication|carrescue' { return 'call' }
        'media|screenshot|screenrecor|preview|scanservice' { return 'media' }
        'audio|ringtone|music' { return 'audio' }
        'cloud|restore|migrate' { return 'cloud' }
        'file|spooler|font|calendar' { return 'files' }
        'pay|invoice|wallet' { return 'payment' }
        'push|notification|commondialog' { return 'alert' }
        'search|helpfeedback' { return 'search' }
        'power|battery' { return 'power' }
        'aibase|aidata|hiai|ailife|awareness|assistant|hiwrite|gesture' { return 'intelligence' }
        default { return 'system' }
    }
}

if ($NoIcons -and $IconDirectory) { throw '已跳过图标同步，不能再指定图标目录。' }
$iconsPath = $IconDirectory
if (!$NoIcons -and !$IconDirectory) {
    $private = Join-Path $PSScriptRoot '..\.routing-icons'
    $binding = Join-Path $private 'device.sha256'
    $key = Get-RoutingDeviceKey $Device
    if ($key -and (Test-Path -LiteralPath $binding -PathType Leaf) -and
        [IO.File]::ReadAllText($binding).Trim() -ceq $key) {
        $iconsPath = Join-Path $private 'png'
    }
}
if ($IconDirectory -and !(Test-Path -LiteralPath $iconsPath -PathType Container)) {
    throw '未找到指定的本地图标目录。'
}
$path = Join-Path ([System.IO.Path]::GetTempPath()) ("hdy-" + [guid]::NewGuid().ToString('N') + '.json')
$before = [Console]::OutputEncoding
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $raw = (hdc.exe -t $Device shell 'bm dump -a -l' 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -or !$raw.StartsWith('[')) { throw 'bm dump -a -l failed on this device.' }
    try {
        $items = @(ConvertFrom-Json -InputObject $raw -ErrorAction Stop)
    } catch { throw 'Unexpected bm response.' }
    if (!($items | Where-Object { $_.bundleName -eq $bundle })) { throw 'Install the Hiddify debug HAP first.' }
    $apps = @($items | Where-Object { $_.bundleName -ne $bundle -and
        $_.bundleName -cmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' -and $_.bundleName.Length -le 128 } |
        ForEach-Object { [ordered]@{ bundleName = [string]$_.bundleName; label = [string]$_.label } })
    if ($apps.Count -eq 0 -or $apps.Count -gt 5000) { throw 'Invalid catalog size.' }
    $payload = ConvertTo-Json -InputObject $apps -Compress
    $remaining = 2MB - [System.Text.Encoding]::UTF8.GetByteCount($payload)
    if ($remaining -lt 0) { throw '应用清单超过 2 MiB。' }
    $included = 0
    $skipped = 0
    if ($iconsPath -and (Test-Path -LiteralPath $iconsPath -PathType Container)) {
        $files = [Collections.Generic.Dictionary[string,IO.FileInfo]]::new([StringComparer]::Ordinal)
        # Removing a personal SVG must also stop transfer of its cached PNG.
        # Explicit -IconDirectory imports are standalone PNGs with no source library.
        foreach ($file in (Get-ChildItem -LiteralPath $iconsPath -Filter '*.png' -File)) {
            if (!$IconDirectory -and !(Test-Path -LiteralPath (Join-Path $private ('svg/' + $file.BaseName + '.svg')) -PathType Leaf)) { continue }
            $files[$file.BaseName] = $file
        }
        $kinds = @{}
        $servicePath = Join-Path $iconsPath 'kinds'
        if (Test-Path -LiteralPath $servicePath -PathType Container) {
            foreach ($file in (Get-ChildItem -LiteralPath $servicePath -Filter '*.png' -File)) {
                if (!$IconDirectory -and !(Test-Path -LiteralPath (Join-Path $private ('svg/kinds/' + $file.BaseName + '.svg')) -PathType Leaf)) { continue }
                $kinds[$file.BaseName] = Read-RoutingIcon $file
            }
        }
        foreach ($app in $apps) {
            if ($files.ContainsKey($app.bundleName)) {
                $png = Read-RoutingIcon $files[$app.bundleName]
            } else {
                if (!$kinds.Count) { continue }
                $kind = Get-ServiceIcon $app.bundleName
                if (!$kind -or !$kinds.ContainsKey($kind)) { continue }
                $png = $kinds[$kind]
            }
            # Base64 is ASCII. Leave room for the iconData field and quotes.
            if (!$png -or $png.Length + 16 -gt $remaining) { $skipped++; continue }
            $app['iconData'] = $png
            $remaining -= $png.Length + 16
            $included++
        }
        if ($included) { $payload = ConvertTo-Json -InputObject $apps -Compress }
    }
    [System.IO.File]::WriteAllText($path, $payload, [System.Text.UTF8Encoding]::new($false))
    $sent = hdc.exe -t $Device file send -b $bundle $path $dest 2>&1 | Out-String
    if ($LASTEXITCODE -or $sent -notmatch 'FileTransfer finish') { throw 'Cannot sync to debug application cache.' }
    "已传送 $($apps.Count) 条应用和服务记录、本地 PNG $included 个。"
    if ($skipped) { Write-Warning "已跳过 $skipped 个无效或超出大小限制的图标，应用条目仍保留。" }
} finally {
    [Console]::OutputEncoding = $before
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}
if ($OwnerBundleName) {
    & "$PSScriptRoot\Sync-OwnerBindings.ps1" -Device $Device -BundleName $OwnerBundleName
}
