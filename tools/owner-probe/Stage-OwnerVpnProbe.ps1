# Optional simulator-only VPN project. Never installs, launches or grants permissions.
$ErrorActionPreference = 'Stop'
$stage = & "$PSScriptRoot\Stage-OwnerProbe.ps1"
$ets = Join-Path $stage 'entry\src\main\ets'
$utf8 = [Text.UTF8Encoding]::new($false)
$manifest = Join-Path $stage 'AppScope\app.json5'
[IO.File]::WriteAllText($manifest, [IO.File]::ReadAllText($manifest).Replace(
  '"com.example.hdyownerprobe"', '"com.example.hdyownerprobevpn"'), $utf8)
[IO.File]::WriteAllText((Join-Path $stage 'AppScope\resources\base\element\string.json'),
  '{"string":[{"name":"app_name","value":"Owner VPN Probe"}]}', $utf8)
[IO.File]::WriteAllText((Join-Path $ets 'EntryAbility.ets'), @'
import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    try {
      stage.loadContent('pages/Index').catch((): void => { hilog.error(0, 'HdyOwnerVpn', 'page-failed'); });
    } catch {
      hilog.error(0, 'HdyOwnerVpn', 'page-failed');
    }
  }
}
'@, $utf8)
foreach ($file in 'OwnerFixture.ets', 'ProbeVpn.ets', 'ProbeClient.ets') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "vpn\$file") -Destination $ets -Force
}
Copy-Item -LiteralPath "$PSScriptRoot\vpn\VpnIndex.ets" -Destination "$ets\pages\Index.ets" -Force
Write-Output $stage
