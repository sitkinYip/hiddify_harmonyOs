# Shared by the installer and the standalone app-list refresh.
function Get-RoutingDeviceKey([string]$Device) {
    # Bind automatic artwork sync to one USB target, never a reusable network endpoint.
    if (!$Device -or $Device.Contains(':')) { return '' }
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Device)))
}

function Resolve-RoutingDevice {
    param([string]$Device)
    $reported = @(hdc.exe list targets)
    if ($LASTEXITCODE) { throw 'HDC 无法列出设备，请检查 USB 调试连接。' }
    $targets = @($reported | ForEach-Object { $_.Trim() } | Where-Object {
        $_ -cmatch '^[A-Za-z0-9][A-Za-z0-9.:_-]*$' -and $_ -notin 'Offline', 'Empty'
    })
    if ($Device) {
        if ($Device -cnotin $targets) { throw '指定设备未连接，请检查 hdc list targets。' }
        return $Device
    }
    if ($targets.Count -eq 0) { throw '未找到设备，请连接手机并允许 USB 调试。' }
    if ($targets.Count -ne 1) { throw '检测到多台设备，请通过 -Device 指定 hdc list targets 中的目标。' }
    return $targets[0]
}

function Assert-HiddifyIdle {
    param([Parameter(Mandatory)][string]$Device)
    $vpn = (hdc.exe -t $Device shell 'pidof com.sitkinyip.hiddify:vpn' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -or ($vpn -and $vpn -notmatch '^\d+(?:\s+\d+)*$')) {
        throw '无法检查 VPN 进程，请检查调试连接。'
    }
    if ($vpn) { throw 'Hiddify VPN 正在运行，请先断开再安装。' }
    $tun = (hdc.exe -t $Device shell 'ifconfig vpn-tun' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE) { throw '无法确认 VPN 网卡状态，请检查调试连接。' }
    if ($tun -match '^(?:ifconfig:\s*)?vpn-tun:\s*No such device$') { return }
    # A different VPN can use the same interface name. Require a real address
    # before allowing it, since ifconfig errors also contain "vpn-tun".
    $addresses = [regex]::Matches($tun, '(?im)^\s*inet6?\s+(?:addr:\s*)?([a-f0-9:.]+)(?=[\s/%]|$)')
    foreach ($match in $addresses) {
        $address = $null
        if (![ipaddress]::TryParse($match.Groups[1].Value, [ref]$address)) {
            throw '无法确认 VPN 网卡状态，请检查调试连接。'
        }
        if ($address.ToString() -in '172.19.0.1', 'fdfe:dcba:9876::1') {
            throw 'Hiddify 隧道仍在使用，请先断开再安装。'
        }
    }
    if (!$addresses.Count -or $tun -notmatch '^vpn-tun:?\s') { throw '无法确认 VPN 网卡状态，请检查调试连接。' }
}
