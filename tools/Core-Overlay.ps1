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
$mapping["$Core\v2\config\ohos_inbounds.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\inbounds_config.go").Path
foreach ($name in 'route','network','log','fetch') {
    $mapping["$Core\v2\hcore\ohos_$name.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\${name}_hcore.go").Path
}
$mapping["$Core\hiddify-sing-box\common\monitoring\ohos_keeptop.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\keeptop_monitoring.go").Path
# Only the system stack's private TCP forwarders need a route back into
# the protected process's VPN. The mixed stack shares these two listeners.
$tun = Join-Path $Core 'hiddify-sing-box\replace\sing-tun'
$system = Join-Path $tun 'stack_system.go'
$systemSource = [IO.File]::ReadAllText($system)
$anchor = 's.listenConfig = listener //H'
if ($systemSource.IndexOf($anchor) -lt 0 -or $systemSource.IndexOf($anchor) -ne $systemSource.LastIndexOf($anchor)) {
    throw 'Review system TCP forwarder against the pinned source.'
}
$generated = Join-Path $OutDir 'hdy-stack-system.go'
$insert = "bindHarmonyListener(&listener, s.tun)`n`t$anchor"
[IO.File]::WriteAllText($generated, $systemSource.Replace($anchor, $insert), [Text.UTF8Encoding]::new($false))
$mapping[$system] = $generated
$mapping["$tun\ohos_listener.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\listener_tun.go").Path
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
# Let the pinned implementation obtain X25519 agreement from HUKS. Leave
# its wire formats, password paths, authentication and KDFs unchanged.
$secret = "$Core\hiddify-sing-box\hiddify\secret"
$mapping["$secret\ohos_agreement.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\agreement_secret.go").Path
foreach ($file in 'secret','envelope') {
    $path = "$secret\$file.go"
    $source = [IO.File]::ReadAllText($path)
    $fn = if ($file -eq 'secret') { 'contentKey' } else { 'envelopeKey' }
    $edits = @{ "func $fn(priv *ecdh.PrivateKey," = "func $fn(priv HarmonyAgreement," }
    if ($file -eq 'secret') {
        $edits['func appPrivateKey() (*ecdh.PrivateKey, error) {'] =
            'func appPrivateKey() (HarmonyAgreement, error) { if HarmonyRecipient != nil { return HarmonyRecipient() }'
    }
    foreach ($anchor in $edits.Keys) {
        if ($source.IndexOf($anchor) -lt 0 -or $source.IndexOf($anchor) -ne $source.LastIndexOf($anchor)) {
            throw 'Review config key provider against the pinned source.'
        }
        $source = $source.Replace($anchor, $edits[$anchor])
    }
    $generated = Join-Path $OutDir "hdy-$file.go"
    [IO.File]::WriteAllText($generated, $source, [Text.UTF8Encoding]::new($false))
    $mapping[$path] = $generated
}
$body = @{ Replace = $mapping } | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText($overlay, $body, [Text.UTF8Encoding]::new($false))
$overlay
