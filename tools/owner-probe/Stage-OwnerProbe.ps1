# Creates an unsigned, separate simulator project under .research.
# This script never builds, installs, launches or targets a device.
$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath "$PSScriptRoot\..\..").FullName
$stage = Join-Path $root ('.research\owner-probe-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path "$stage\entry\src\main\ets\pages", "$stage\entry\src\main\resources\base\profile", "$stage\hvigor"
Copy-Item -LiteralPath "$root\AppScope" -Destination $stage -Recurse
$null = New-Item -ItemType Directory -Path "$stage\entry\src\main\resources\base\element"
Copy-Item -LiteralPath "$root\entry\src\main\resources\base\element\color.json" -Destination "$stage\entry\src\main\resources\base\element"
Copy-Item -LiteralPath "$root\hvigorfile.ts","$root\oh-package.json5" -Destination $stage
Copy-Item -LiteralPath "$root\hvigor\hvigor-config.json5" -Destination "$stage\hvigor"
Copy-Item -LiteralPath "$PSScriptRoot\OwnerProbe.ets" -Destination "$stage\entry\src\main\ets"
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-ProbeSource([string]$Relative, [string]$Content) {
    [IO.File]::WriteAllText((Join-Path $stage $Relative), $Content, $utf8)
}
$profile = Get-Content -LiteralPath "$root\build-profile.template.json5" -Raw | ConvertFrom-Json
$profile.app.products[0].PSObject.Properties.Remove('signingConfig')
Write-ProbeSource 'build-profile.json5' ($profile | ConvertTo-Json -Depth 20)
Write-ProbeSource 'AppScope/app.json5' @'
{"app":{"bundleName":"com.example.hdyownerprobe","vendor":"example","versionCode":1,"versionName":"1.0.0","icon":"$media:hiddify","label":"$string:app_name"}}
'@
Write-ProbeSource 'AppScope/resources/base/element/string.json' '{"string":[{"name":"app_name","value":"Owner Probe"}]}'
Write-ProbeSource 'entry/hvigorfile.ts' @'
import { hapTasks } from '@ohos/hvigor-ohos-plugin';
export default { system: hapTasks, plugins: [] };
'@
Write-ProbeSource 'entry/oh-package.json5' '{"name":"entry","version":"1.0.0","dependencies":{}}'
Write-ProbeSource 'entry/build-profile.json5' '{"apiType":"stageMode","targets":[{"name":"default"}]}'
Write-ProbeSource 'entry/src/main/module.json5' @'
{
  "module": {
    "name": "entry", "type": "entry", "mainElement": "EntryAbility",
    "deviceTypes": ["phone"], "deliveryWithInstall": true, "installationFree": false,
    "pages": "$profile:main_pages",
    "requestPermissions": [
      {"name":"ohos.permission.INTERNET"},
      {"name":"ohos.permission.GET_NETWORK_INFO"},
      {"name":"ohos.permission.GET_BUNDLE_INFO"}
    ],
    "abilities":[{"name":"EntryAbility","srcEntry":"./ets/EntryAbility.ets","exported":true,
      "startWindowIcon":"$media:hiddify","startWindowBackground":"$color:start_window_background",
      "skills":[{"entities":["entity.system.home"],"actions":["ohos.want.action.home"]}]}],
    "extensionAbilities":[{"name":"ProbeVpn","type":"vpn","srcEntry":"./ets/ProbeVpn.ets","exported":false}]
  }
}
'@
Write-ProbeSource 'entry/src/main/resources/base/profile/main_pages.json' '{"src":["pages/Index"]}'
Write-ProbeSource 'entry/src/main/ets/ProbeVpn.ets' @'
import { VpnExtensionAbility } from '@kit.NetworkKit';
export default class ProbeVpn extends VpnExtensionAbility {}
'@
Write-ProbeSource 'entry/src/main/ets/EntryAbility.ets' @'
import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    stage.loadContent('pages/Index');
  }
}
'@
Write-ProbeSource 'entry/src/main/ets/pages/Index.ets' @'
import { runOwnerProbe } from '../OwnerProbe';
@Entry
@Component
struct Index {
  @State result: string = '';

  aboutToAppear(): void {
    runOwnerProbe().then((text: string): void => { this.result = text; });
  }

  build() {
    Column() {
      Text(this.result).fontSize(18).lineHeight(32)
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
'@
Write-Output $stage
