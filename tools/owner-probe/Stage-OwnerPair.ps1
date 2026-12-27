# Generate three isolated, unsigned device projects only. No device, signing
# or installation commands. The two original emulator projects are unchanged.
# For a fresh phone, generate -ClientsOnly first. After installing A and B,
# verify their distinct UIDs locally and pass -ObserverOnly -ClientAUid ... -ClientBUid ...
# Never reuse the observer on another user/device or after reinstalling a client.
[CmdletBinding()]
param(
    [string]$ClientAUid,
    [string]$ClientBUid,
    [switch]$ClientsOnly,
    [switch]$ObserverOnly
)
$ErrorActionPreference = 'Stop'
if ($ClientsOnly) {
    if ($ObserverOnly -or $PSBoundParameters.ContainsKey('ClientAUid') -or $PSBoundParameters.ContainsKey('ClientBUid')) {
        throw 'Use -ClientsOnly without UID or observer options.'
    }
    $roles = 'a', 'b'
} else {
    foreach ($id in $ClientAUid, $ClientBUid) {
        if ($id -notmatch '\A[1-9][0-9]{0,9}\z' -or [long]$id -gt [int]::MaxValue) {
            throw 'Pass two verified positive client UIDs or use -ClientsOnly.'
        }
    }
    if ($ClientAUid -eq $ClientBUid) {
        throw 'The two clients must have distinct UIDs.'
    }
    $roles = if ($ObserverOnly) { 'vpn' } else { 'vpn', 'a', 'b' }
}
$utf8 = [Text.UTF8Encoding]::new($false)
foreach ($role in $roles) {
    $project = & "$PSScriptRoot\Stage-OwnerProbe.ps1"
    $ets = Join-Path $project 'entry\src\main\ets'
    $manifest = Join-Path $project 'AppScope\app.json5'
    $module = Join-Path $project 'entry\src\main\module.json5'
    $bundle = 'com.sitkinyip.hdyowner' + $role
    $label = 'Owner ' + $role.ToUpperInvariant()
    $app = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    $app.app.bundleName = $bundle
    [IO.File]::WriteAllText($manifest, ($app | ConvertTo-Json -Depth 16), $utf8)
    [IO.File]::WriteAllText((Join-Path $project 'AppScope\resources\base\element\string.json'),
      (@{string=@(@{name='app_name';value=$label})} | ConvertTo-Json -Depth 4), $utf8)
    Remove-Item -LiteralPath "$ets\OwnerProbe.ets"
    [IO.File]::WriteAllText("$ets\EntryAbility.ets", @'
import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
export default class EntryAbility extends UIAbility {
  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      await stage.loadContent('pages/Index');
    } catch {
      hilog.error(0, 'HdyOwnerPair', 'page-failed');
    }
  }
}
'@, $utf8)
    Copy-Item -LiteralPath "$PSScriptRoot\vpn\OwnerFixture.ets", "$PSScriptRoot\device\DeviceFixture.ets" -Destination $ets
    if ($role -eq 'vpn') {
        # Device-local ground truth goes only into the ignored observer project.
        [IO.File]::WriteAllText("$ets\ExpectedOwners.ets",
          "export const EXPECTED: number[] = [$ClientAUid, $ClientBUid];", $utf8)
        Copy-Item -LiteralPath "$PSScriptRoot\device\ProbeVpn.ets" -Destination $ets -Force
        Copy-Item -LiteralPath "$PSScriptRoot\device\ObserverIndex.ets" -Destination "$ets\pages\Index.ets" -Force
    } else {
        $config = Get-Content -LiteralPath $module -Raw | ConvertFrom-Json
        $config.module.PSObject.Properties.Remove('extensionAbilities')
        $config.module.requestPermissions = @($config.module.requestPermissions |
            Where-Object { $_.name -ne 'ohos.permission.GET_BUNDLE_INFO' })
        [IO.File]::WriteAllText($module, ($config | ConvertTo-Json -Depth 16), $utf8)
        Remove-Item -LiteralPath "$ets\ProbeVpn.ets"
        Copy-Item -LiteralPath "$PSScriptRoot\device\Client.ets" -Destination $ets
        Copy-Item -LiteralPath "$PSScriptRoot\device\ClientIndex.ets" -Destination "$ets\pages\Index.ets" -Force
    }
    [pscustomobject]@{Role=$role; Bundle=$bundle; Label=$label; Project=$project}
}
