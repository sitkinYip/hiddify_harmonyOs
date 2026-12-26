# Optional larger comparison. Only the pinned public SRS files are fetched.
# The sample domains are evaluated locally and never visited or resolved.
[CmdletBinding()]
param(
    [string]$GoRoot = "$env:LOCALAPPDATA\HarmonyOS\Hiddify\go",
    [switch]$Offline
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$dest = "$root\.research\geo-extra"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
$sager = 'https://raw.githubusercontent.com/SagerNet/sing-geosite/e3b748b84f88df0a1b0fd793722aa91a12bf13bf'
$meta = 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/3136ff1071dc3189e43f31912dce6e48b63610ad/geo/geosite'
$references = @(
    @{ Name = 'geosite-geolocation-!cn.srs'; Uri = "$sager/geosite-geolocation-!cn.srs"
       SHA256 = '97a2e49d4eb32d3d56499301296dc221c016a8f85c13ceeac6f134f27b41017c' },
    @{ Name = 'MetaCubeX-sing-geolocation-!cn.srs'; Uri = "$meta/geolocation-!cn.srs"
       SHA256 = 'db5cc7883b1652ab9b49843c6c2dd84c2eab8e6f4b118a329261ab0954f23335' },
    @{ Name = 'MetaCubeX-sing-cn.srs'; Uri = "$meta/cn.srs"
       SHA256 = '98d931e7e6ec3f045e010d03f3ef2f08c05c33fd38ec04bffa617991666a7ceb' }
)
foreach ($item in $references) {
    $path = Join-Path $dest $item.Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        if ($Offline) { throw "Missing comparison file $path" }
        Invoke-WebRequest -Uri $item.Uri -OutFile $path -TimeoutSec 30
    }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $item.SHA256) {
        throw "Unexpected reference checksum for $path"
    }
}
& "$PSScriptRoot\Test-Loopback.ps1" -GoRoot $GoRoot -GeoComparisonDirectory $dest
