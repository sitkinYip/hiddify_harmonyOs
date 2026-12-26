# Expose the pinned core's service checker in this build without modifying the checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Core, [Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'
$overlay = Join-Path $OutDir 'hdy-overlay.json'
$target = Join-Path $Core 'v2\hcore\ohos_metadata.go'
$source = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\metadata_hcore.go").Path
$mapping = @{ $target = $source }
foreach ($name in 'route','network') {
    $mapping["$Core\v2\hcore\ohos_$name.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\${name}_hcore.go").Path
}
$mapping["$Core\hiddify-sing-box\common\monitoring\ohos_keeptop.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\keeptop_monitoring.go").Path
$body = @{ Replace = $mapping } | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText($overlay, $body, [Text.UTF8Encoding]::new($false))
$overlay
