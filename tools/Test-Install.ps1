# Run with pwsh -NoProfile -File .\tools\Test-Install.ps1. Only the scripts
# under test are copied. No DevEco installation, signing profile or phone is used.
#requires -Version 7.0
$ErrorActionPreference = 'Stop'

$check = {
    $ErrorActionPreference = 'Stop'
    Set-Location -LiteralPath $PSScriptRoot
    $env:Path = $PSScriptRoot
    $env:TEMP = $env:TMP = $env:TMPDIR = $PSScriptRoot
    $env:DEVECO_HOME = $env:DEVECO_PATH = $env:DEVECO_SDK_HOME = $PSScriptRoot
    $bundleId = 'com.sitkinyip.hiddify'
    $signed = Join-Path $PSScriptRoot 'entry/build/default/outputs/default/entry-default-signed.hap'
    New-Item -ItemType Directory -Path (Split-Path -Parent $signed) -Force | Out-Null
    function New-FixtureHap([string]$id = $bundleId, [bool]$debuggable = $true, [string]$module = 'entry', [switch]$PrivateIcon) {
        $manifest = @{ app = @{ bundleName = $id; debug = $debuggable }; module = @{ name = $module } }
        if (Test-Path -LiteralPath $signed) { Remove-Item -LiteralPath $signed }
        $zip = [IO.Compression.ZipFile]::Open($signed, [IO.Compression.ZipArchiveMode]::Create)
        try {
            if ($PrivateIcon) { [void]$zip.CreateEntry('resources/rawfile/routing-icons/org.test.mail.svg') }
            $writer = [IO.StreamWriter]::new($zip.CreateEntry('module.json').Open())
            try { $writer.Write((ConvertTo-Json -InputObject $manifest -Compress)) }
            finally { $writer.Dispose() }
        } finally { $zip.Dispose() }
    }
    New-FixtureHap
    Set-Content -LiteralPath ($signed.Replace('-signed.', '-unsigned.')) -Value 'wrong HAP'
    $calls = [System.Collections.Generic.List[string]]::new()
    $oldReceipt = '01-01 01:00:00.000 4321 4321 I A00000/com.sitkinyip.hiddify/HdyCatalog: import '
    $newReceipt = '01-01 01:00:03.000 4321 4321 I A00000/com.sitkinyip.hiddify/HdyCatalog: import '
    # A single synthetic 1×1 grayscale PNG with alpha, no device resources.
    $onePixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='

    # Exercise the default build branch against an empty profile and two fake ABIs.
    Set-Content -LiteralPath "$PSScriptRoot/build-profile.json5" -Value '{}'
    New-Item -ItemType Directory -Path "$PSScriptRoot/native/go", "$PSScriptRoot/entry/oh_modules" -Force | Out-Null
    Set-Content -LiteralPath "$PSScriptRoot/native/go/main.go" -Value 'package main'
    Set-Content -LiteralPath "$PSScriptRoot/entry/oh_modules/libhiddify.so" -Value 'fixture'
    foreach ($abiName in 'arm64-v8a', 'x86_64') {
        $abiPath = New-Item -ItemType Directory -Path "$PSScriptRoot/entry/libs/$abiName" -Force
        Set-Content -LiteralPath "$($abiPath.FullName)/libhdygo.so" -Value 'fixture'
    }
    Set-Content -LiteralPath "$PSScriptRoot/tools/Build-Core.ps1" -Value '$calls.Add("core")'
    function ohpm.bat {
        if (($args -join ' ') -ne 'install --all') { throw 'Unexpected ohpm call.' }
        $calls.Add('dependencies')
        $global:LASTEXITCODE = 0
    }
    function devecocli.cmd {
        if (($args -join ' ') -ne 'build') { throw 'Unexpected DevEco command.' }
        $calls.Add('build')
        $global:LASTEXITCODE = 0
        if ($caseName -eq 'build-error') { return '> hvigor BUILD FAILED' }
        if ($caseName -eq 'fresh-build') {
            $item = Get-Item -LiteralPath $signed
            $item.LastWriteTimeUtc = $item.LastWriteTimeUtc.AddSeconds(10)
        } elseif ($caseName -ne 'stale-hap') {
            '> hvigor UP-TO-DATE :entry:default@SignHap'
        }
        '> hvigor BUILD SUCCESSFUL'
    }

    # Commands are allowlisted so uninstall, clear, wrong devices, and unscoped
    # operations fail even in tests where a failure was otherwise expected.
    function hdc.exe {
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -eq 'list targets') {
            if ($caseName -eq 'disconnected') { return '[Empty]' }
            if ($caseName -eq 'targets-error') { $global:LASTEXITCODE = 1 }
            if ($caseName -eq 'replaced' -and $calls.Contains('install')) { return 'test-other' }
            if ($caseName -eq 'moved' -and $calls.Contains('build')) { return 'test-other' }
            if ($caseName -in 'ambiguous', 'explicit') { 'test-other' }
            return 'test-target'
        }
        if ($args[0] -ne '-t' -or $args[1] -ne 'test-target') {
            $calls.Add('wrong-device')
            throw 'Expected an explicit device target.'
        }
        $command = $args[2..($args.Length - 1)] -join ' '
        switch -Regex ($command) {
            '^shell ifconfig vpn-tun' {
                if ($caseName -eq 'tunnel') { return "vpn-tun Link encap:UNSPEC`n  inet addr:172.19.0.1" }
                if ($caseName -eq 'tunnel6') { return "vpn-tun: flags=1`n  inet6 fdfe:dcba:9876::1/64" }
                if ($caseName -eq 'other-vpn') { return "vpn-tun Link encap:UNSPEC`n  inet addr:192.0.2.1" }
                if ($caseName -eq 'tunnel-denied') { return 'ifconfig: vpn-tun: Permission denied' }
                if ($caseName -eq 'tunnel-invalid') { return "vpn-tun: flags=1`n  inet 300.99.0.1" }
                if ($caseName -eq 'tunnel-unknown') { return '[Fail] communication failure' }
                return 'ifconfig: vpn-tun: No such device'
            }
            '^shell pidof com\.sitkinyip\.hiddify:vpn' {
                if ($caseName -eq 'busy' -and $calls.Contains('build')) { return '5678' }
                if ($caseName -eq 'process') { return '1234' }
                if ($caseName -eq 'process-unknown') { return '[Fail] communication failure' }
                return ''
            }
            '^shell pidof com\.sitkinyip\.hiddify$' {
                if (!$calls.Contains('send') -or !$calls.Contains('launch')) { $calls.Add('unexpected-check') }
                return '4321'
            }
            '^shell hilog -x -T HdyCatalog$' {
                if ($calls.Contains('install') -or $options.NoLaunch -or $options.SkipCatalog -or $probe.BaselineRead) {
                    $calls.Add('unexpected-baseline')
                }
                $probe.BaselineRead = $true
                if ($caseName -eq 'baseline-error') { return '[Fail] PRIVATE_MARKER' }
                if ($caseName -eq 'baseline-exit') { $global:LASTEXITCODE = 1 }
                if ($caseName -eq 'empty-log') { return }
                'I A00000/com.sitkinyip.hiddify/HdyCatalog: PRIVATE_MARKER'
                $oldReceipt + 'ok'
                return $oldReceipt + 'failed'
            }
            '^shell hilog -x -P 4321 -T HdyCatalog$' {
                if (!$calls.Contains('send') -or !$calls.Contains('launch')) { $calls.Add('unexpected-log') }
                $probe.CatalogPolls++
                if ($caseName -eq 'receipt-exit') { $global:LASTEXITCODE = 1 }
                if ($caseName -like 'stale-*') {
                    if ($caseName -eq 'stale-failure') { $oldReceipt + 'failed' } else { $oldReceipt + 'ok' }
                    if ($probe.CatalogPolls -eq 1) { return }
                }
                'I A00000/com.sitkinyip.hiddify/HdyCatalog: PRIVATE_MARKER'
                if ($caseName -in 'import-error', 'stale-success') { return $newReceipt + 'failed' }
                return $newReceipt + 'ok'
            }
            '^install -r ' {
                if (!$options.NoLaunch -and !$options.SkipCatalog -and !$probe.BaselineRead) { $calls.Add('missing-baseline') }
                if ($args.Count -ne 5 -or [IO.Path]::GetFullPath($args[4]) -ne $signed) {
                    $calls.Add('wrong-hap')
                    throw 'Expected the signed HAP as one argument.'
                }
                $calls.Add('install')
                if ($caseName -eq 'install-error') { return 'msg:error: failed to install bundle. code:9568289' }
                if ($caseName -eq 'install-exit') { $global:LASTEXITCODE = 1 }
                return '[Info]App install path:fixture.hap msg:install bundle successfully.'
            }
            '^shell bm dump -a -l$' {
                $calls.Add('list')
                if ($caseName -eq 'bad-data') { return 'invalid PRIVATE_MARKER' }
                if ($caseName -eq 'catalog-budget') {
                    return '[{"bundleName":"com.sitkinyip.hiddify"},{"bundleName":"org.test.mail","label":"' +
                        $budgetLabel + '"}]'
                }
                return '[{"bundleName":"com.sitkinyip.hiddify","label":"Self"},{"bundleName":"org.test.mail","label":"测试邮件","extra":"PRIVATE_MARKER"},{"bundleName":"bad/name","label":"Invalid"}]'
            }
            '^file send -b ' {
                $calls.Add('send')
                if ($args[5] -ne $bundleId -or $args[7] -ne 'data/storage/el2/base/haps/entry/cache/hiddify-apps.json') {
                    $calls.Add('wrong-cache')
                    throw 'Expected the Hiddify private cache.'
                }
                $sentFile = $probe.SentFile = $args[6]
                $data = Get-Content -Raw -Encoding utf8 -LiteralPath $sentFile | ConvertFrom-Json -NoEnumerate
                $expectedLabel = if ($caseName -eq 'catalog-budget') { $budgetLabel } else { '测试邮件' }
                if ($data -isnot [array] -or $data.Count -ne 1 -or $data[0].bundleName -cne 'org.test.mail' -or
                    $data[0].label -cne $expectedLabel -or $data[0].extra -or (Get-Item -LiteralPath $sentFile).Length -gt 2MB) {
                    $calls.Add('bad-payload')
                    throw 'Unexpected catalog data.'
                }
                $expectedIcon = if ($caseName -in 'icon', 'default-icon') { $onePixel } else { '' }
                if ([string]$data[0].iconData -cne $expectedIcon) {
                    $calls.Add('bad-icon')
                    throw 'Expected only the valid icon matching this installed app.'
                }
                if ($caseName -eq 'transfer-error') { return '[Fail] transfer rejected' }
                if ($caseName -eq 'transfer-exit') { $global:LASTEXITCODE = 1 }
                return 'FileTransfer finish, Size:67, File count = 1'
            }
            '^shell aa start -a EntryAbility -b com\.sitkinyip\.hiddify$' {
                $calls.Add('launch')
                if ($caseName -eq 'launch-error') { return 'error: failed to start ability' }
                return 'start ability successfully.'
            }
            default {
                $calls.Add("unexpected $command")
                throw 'Unexpected HDC request.'
            }
        }
    }

    function Test-InstallCase([string]$caseName, [string]$expected, [hashtable]$options = @{}, [switch]$Fails, [switch]$Build) {
        $calls.Clear()
        $probe = [pscustomobject]@{ SentFile = ''; BaselineRead = $false; CatalogPolls = 0 }
        $problem = ''
        $output = [Collections.Generic.List[string]]::new()
        try {
            if (!$Build) { $options.SkipBuild = $true }
            & "$PSScriptRoot/tools/Install.ps1" @options *>&1 | ForEach-Object { $output.Add([string]$_) }
        } catch {
            $problem = $_.Exception.Message
        }
        $actual = $calls -join ' '
        if ($caseName -like 'stale-*' -and $caseName -ne 'stale-hap' -and $probe.CatalogPolls -ne 2) {
            throw "$caseName expected 2 import polls, got $($probe.CatalogPolls). $problem"
        }
        if ($actual -ne $expected -or [bool]$problem -ne $Fails.IsPresent) {
            throw "$caseName expected '$expected', got '$actual'. $problem $output"
        }
        if ($probe.SentFile -and (Test-Path -LiteralPath $probe.SentFile)) { throw "$caseName left a catalog on disk." }
        if ("$output $problem" -match 'PRIVATE_MARKER|org\.test\.mail|测试邮件|iVBORw0KGgo') { throw "$caseName disclosed app data." }
        "PASS $caseName"
    }

    Test-InstallCase 'default' 'build install list send launch' -Build
    Test-InstallCase 'fresh-build' 'build install list send launch' -Build
    Test-InstallCase 'build-error' 'build' -Build -Fails
    Test-InstallCase 'stale-hap' 'build' -Build -Fails
    Test-InstallCase 'moved' 'build' -Build -Fails
    Test-InstallCase 'busy' 'build' -Build -Fails
    Remove-Item -LiteralPath "$PSScriptRoot/entry/libs/x86_64/libhdygo.so", "$PSScriptRoot/entry/oh_modules/libhiddify.so"
    Test-InstallCase 'missing-libs' 'core dependencies build install list send launch' -Build
    Test-InstallCase 'skip-build' 'install list send launch'
    Test-InstallCase 'explicit' 'install list send launch' @{ Device = 'test-target' }
    Test-InstallCase 'no-launch' 'install list send' @{ NoLaunch = $true }
    Test-InstallCase 'no-catalog' 'install launch' @{ SkipCatalog = $true }
    Test-InstallCase 'install-only' 'install' @{ SkipCatalog = $true; NoLaunch = $true }
    Test-InstallCase 'disconnected' '' -Fails
    Test-InstallCase 'targets-error' '' -Fails
    Test-InstallCase 'ambiguous' '' -Fails
    Test-InstallCase 'unknown' '' @{ Device = 'missing' } -Fails
    Test-InstallCase 'tunnel' '' -Fails
    Test-InstallCase 'tunnel6' '' -Fails
    Test-InstallCase 'other-vpn' 'install list send launch'
    Test-InstallCase 'tunnel-denied' '' -Fails
    Test-InstallCase 'tunnel-invalid' '' -Fails
    Test-InstallCase 'process' '' -Fails
    Test-InstallCase 'tunnel-unknown' '' -Fails
    Test-InstallCase 'process-unknown' '' -Fails
    Test-InstallCase 'baseline-error' '' -Fails
    Test-InstallCase 'baseline-exit' '' -Fails
    Test-InstallCase 'empty-log' 'install list send launch'
    Test-InstallCase 'stale-success' 'install list send launch' -Fails
    Test-InstallCase 'stale-failure' 'install list send launch'
    Test-InstallCase 'stale-repeat' 'install list send launch'
    Test-InstallCase 'receipt-exit' 'install list send launch' -Fails
    Test-InstallCase 'install-error' 'install' -Fails
    Test-InstallCase 'install-exit' 'install' -Fails
    Test-InstallCase 'replaced' 'install' -Fails
    Test-InstallCase 'bad-data' 'install list' -Fails
    Test-InstallCase 'transfer-error' 'install list send' -Fails
    Test-InstallCase 'transfer-exit' 'install list send' -Fails
    Test-InstallCase 'launch-error' 'install list send launch' -Fails
    $icons = New-Item -ItemType Directory -Path "$PSScriptRoot/图标 mock"
    $pngPath = Join-Path $icons.FullName 'org.test.mail.png'
    $png = [Convert]::FromBase64String($onePixel)
    [IO.File]::WriteAllBytes((Join-Path $icons.FullName 'org.test.mail.fake.png'), $png)
    Test-InstallCase 'uninstalled-icon' 'install list send launch' @{ IconDirectory = $icons.FullName }
    [IO.File]::WriteAllBytes($pngPath, $png)
    Test-InstallCase 'icon' 'install list send launch' @{ IconDirectory = $icons.FullName }
    Test-InstallCase 'conflicting-options' '' @{ IconDirectory = $icons.FullName; SkipCatalog = $true } -Fails
    # Leave enough bytes for the label, but insufficient room for the image.
    $budgetLabel = 'A' * (2MB - 96)
    Test-InstallCase 'catalog-budget' 'install list send launch' @{ IconDirectory = $icons.FullName }
    [IO.File]::WriteAllBytes($pngPath, $png[0..($png.Length - 2)])
    Test-InstallCase 'incomplete-icon' 'install list send launch' @{ IconDirectory = $icons.FullName }
    $wrongMagic = $png.Clone()
    $wrongMagic[0] = 0
    [IO.File]::WriteAllBytes($pngPath, $wrongMagic)
    Test-InstallCase 'wrong-format' 'install list send launch' @{ IconDirectory = $icons.FullName }
    [IO.File]::WriteAllBytes($pngPath, $png[0..32] + [byte[]]::new(128KB) + $png[33..($png.Length - 1)])
    Test-InstallCase 'oversized-icon' 'install list send launch' @{ IconDirectory = $icons.FullName }
    $png[18] = 2 # Tamper with the IHDR width to claim 513 pixels.
    [IO.File]::WriteAllBytes($pngPath, $png)
    Test-InstallCase 'invalid-width' 'install list send launch' @{ IconDirectory = $icons.FullName }
    Test-InstallCase 'import-error' 'install list send launch' -Fails
    $defaultIcons = New-Item -ItemType Directory -Path "$PSScriptRoot/.routing-icons/png" -Force
    $sources = New-Item -ItemType Directory -Path "$PSScriptRoot/.routing-icons/svg" -Force
    $art = New-Item -ItemType File -Path "$($sources.FullName)/org.test.mail.svg"
    [IO.File]::WriteAllBytes((Join-Path $defaultIcons.FullName 'org.test.mail.png'), [Convert]::FromBase64String($onePixel))
    Test-InstallCase 'unbound' 'install list send launch'
    $binding = "$PSScriptRoot/.routing-icons/device.sha256"
    [IO.File]::WriteAllText($binding, 'wrong-device')
    Test-InstallCase 'different-device' 'install list send launch'
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('test-target')))
    [IO.File]::WriteAllText($binding, $key)
    Test-InstallCase 'default-icon' 'install list send launch'
    Test-InstallCase 'without-icons' 'install list send launch' @{ NoIcons = $true }
    Remove-Item -LiteralPath $art.FullName
    Test-InstallCase 'removed-source' 'install list send launch'
    Test-InstallCase 'conflicting-icons' '' @{ IconDirectory = $icons.FullName; NoIcons = $true } -Fails
    New-FixtureHap -PrivateIcon
    Test-InstallCase 'private-assets' '' -Fails
    New-FixtureHap -id 'org.test.wrong'
    Test-InstallCase 'wrong-bundle' '' -Fails
    New-FixtureHap -module 'other'
    Test-InstallCase 'wrong-module' '' -Fails
    New-FixtureHap -debuggable $false
    Test-InstallCase 'not-debug' '' -Fails
    Remove-Item -LiteralPath $signed
    Test-InstallCase 'unsigned-only' '' -Fails
    New-Item -ItemType File -Path "$PSScriptRoot/done" | Out-Null
}

$base = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName
$name = 'hiddify install test ' + [guid]::NewGuid().ToString('N')
$fixture = New-Item -ItemType Directory -Path (Join-Path $base $name)
try {
    $tools = Join-Path $fixture.FullName 'tools'
    $stub = Join-Path $tools 'harmonyos-windows/scripts'
    New-Item -ItemType Directory -Path $stub -Force | Out-Null
    Set-Content -LiteralPath "$stub/Use-DevEco.ps1" -Value '# Deliberately empty'
    foreach ($file in 'Install.ps1', 'RoutingDevice.ps1', 'Sync-RoutingApps.ps1') {
        Copy-Item -LiteralPath "$PSScriptRoot/$file" -Destination $tools
    }
    $runner = Join-Path $fixture.FullName 'run.ps1'
    Set-Content -LiteralPath $runner -Value $check.ToString() -Encoding utf8
    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $runner
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath "$($fixture.FullName)/done")) {
        throw 'Install regression test failed.'
    }
} finally {
    $target = Get-Item -LiteralPath $fixture.FullName
    if ($target.Name -ne $name -or $target.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator($base) -or
        $target.LinkType) { throw 'Unexpected test directory.' }
    Remove-Item -LiteralPath $target.FullName -Recurse -Force
}
