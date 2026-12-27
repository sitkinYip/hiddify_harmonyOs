# Expose the pinned core's service checker in this build without modifying the checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Core, [Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'
$overlay = Join-Path $OutDir 'hdy-overlay.json'
$target = Join-Path $Core 'v2\hcore\ohos_metadata.go'
$source = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\metadata_hcore.go").Path
$mapping = @{ $target = $source }
$mapping["$Core\v2\config\ohos_rule_groups.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\rule_groups_config.go").Path
$mapping["$Core\v2\config\ohos_dns.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\dns_config.go").Path
foreach ($name in 'route','network','log','fetch') {
    $mapping["$Core\v2\hcore\ohos_$name.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\${name}_hcore.go").Path
}
$mapping["$Core\hiddify-sing-box\common\monitoring\ohos_keeptop.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\keeptop_monitoring.go").Path
# HarmonyOS supports client endpoints only. Use sing-box's client UDP
# transport over the same dialer as other protocols, including detours.
# Exercise that exact path in the Windows integration build as well.
$wg = Join-Path $Core 'hiddify-sing-box\transport\wireguard\endpoint.go'
$wgSource = [IO.File]::ReadAllText($wg)
$anchor = 'udpListener, isUDPListener := common.Cast[dialer.UDPListener](e.options.Dialer)'
if ($wgSource.IndexOf($anchor) -lt 0 -or $wgSource.IndexOf($anchor) -ne $wgSource.LastIndexOf($anchor)) {
    throw 'Review WireGuard transport against the pinned source.'
}
$wgGenerated = Join-Path $OutDir 'hdy-wg-endpoint.go'
$wgClient = "$anchor`n`tif e.options.ListenPort == 0 {`n`t`tisUDPListener = false`n`t}"
[IO.File]::WriteAllText($wgGenerated, $wgSource.Replace($anchor, $wgClient), [Text.UTF8Encoding]::new($false))
$mapping[$wg] = $wgGenerated
$body = @{ Replace = $mapping } | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText($overlay, $body, [Text.UTF8Encoding]::new($false))
$overlay
