# Windows-only data-plane integration test. No physical NIC, Internet or
# device is required. All host listeners bind temporary loopback ports.
[CmdletBinding(DefaultParameterSetName='All')]
param(
    [string]$GoRoot = "$env:LOCALAPPDATA\HarmonyOS\Hiddify\go",
    [string]$GeoComparisonDirectory = '',
    [Parameter(ParameterSetName='Memory')][switch]$MemoryOnly,
    [Parameter(ParameterSetName='Stacks')][switch]$StacksOnly
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$core = "$root\upstream\hiddify-core-v6.2.1"
$dest = "$root\.research\go-agent\loopback"
if ($StacksOnly) { $dest += '-stacks' }
if ($MemoryOnly) { $dest += '-memory' }
$env:GOROOT = $GoRoot
$env:Path = "$GoRoot\bin;$env:Path"
$env:GOENV = 'off'
$env:GOWORK = 'off'
$env:GOTOOLCHAIN = 'local'
$env:GOOS = 'windows'
$env:GOARCH = 'amd64'
$env:CGO_ENABLED = '0'
New-Item -ItemType Directory -Force $dest | Out-Null
$native = "$root\native\go"
# Share the production platform API stubs. The test only substitutes the OHOS
# file descriptors and Network Kit, both unavailable on the Windows host.
$platform = Get-Content -LiteralPath "$native\platform.go" -Raw
$index = $platform.IndexOf('func (*platform) Initialize(')
if ($index -lt 0) { throw 'Review platform.go and update the loopback test.' }
$mock = Get-Content -LiteralPath "$PSScriptRoot\loopback_windows.go" -Raw
Set-Content -LiteralPath "$dest\loopback.go" -Value ($mock + "`n" + $platform.Substring($index)) -Encoding utf8
Copy-Item -LiteralPath "$PSScriptRoot\control_windows.go" -Destination "$dest\control.go" -Force
Copy-Item -LiteralPath "$PSScriptRoot\bandwidth_windows.go" -Destination "$dest\bandwidth.go" -Force
Copy-Item -LiteralPath "$PSScriptRoot\chain_windows.go" -Destination "$dest\chain_fixture.go" -Force
Copy-Item -LiteralPath "$PSScriptRoot\provider_windows.go" -Destination "$dest\provider_fixture.go" -Force
$files = @("$dest\loopback.go", "$dest\control.go", "$dest\bandwidth.go", "$dest\chain_fixture.go", "$dest\provider_fixture.go")
Copy-Item -LiteralPath "$native\chain_group.go" -Destination $dest -Force
$files += "$dest\chain_group.go"
Copy-Item -LiteralPath "$native\journal.go","$native\switch_log.go","$PSScriptRoot\journal_windows.go" -Destination $dest -Force
$files += "$dest\journal.go", "$dest\switch_log.go", "$dest\journal_windows.go"
foreach ($name in 'routing','coverage','management','fake_dns','policy','health','regions','udp','metadata','connections','routeprobe','keeptop','checks','vpn_peers','owner','memory','path_log') {
    Copy-Item -LiteralPath "$PSScriptRoot\${name}_windows.go" -Destination "$dest\${name}_fixture.go" -Force
    $files += "$dest\${name}_fixture.go"
}
foreach ($name in 'engine.go','echo.go','proxy.go','stats.go','health.go','regions.go','subscription.go','settings.go','routing.go','rulesets.go','policy_dns.go','management.go','chain.go','provider.go','probes.go','path_check.go','command.go','auto.go','reload.go','metadata.go','connections.go','routeprobe.go','keeptop.go','checks.go') {
    Copy-Item -LiteralPath "$native\$name" -Destination "$dest\$name" -Force
    $files += "$dest\$name"
}
Copy-Item -LiteralPath "$native\routegroups.go" -Destination "$dest\routegroups.go" -Force
$files += "$dest\routegroups.go"
Copy-Item -LiteralPath "$native\profile_fetch.go","$PSScriptRoot\profile_fetch_windows.go" -Destination $dest -Force
$files += "$dest\profile_fetch.go", "$dest\profile_fetch_windows.go"
Copy-Item -LiteralPath "$PSScriptRoot\profile_graph_windows.go" -Destination $dest -Force
$files += "$dest\profile_graph_windows.go"
Copy-Item -LiteralPath "$PSScriptRoot\mixed_windows.go" -Destination $dest -Force
$files += "$dest\mixed_windows.go"
foreach ($name in 'profile_graph.go','vpn_login.go','editor.go','profile_protection.go','filternet.go','budget.go','owner.go','owner_rules.go','nat.go') {
    Copy-Item -LiteralPath "$native\$name" -Destination $dest -Force
    $files += "$dest\$name"
}
Push-Location -LiteralPath $core
try {
    if ((git rev-parse HEAD) -ne 'bb574df75ae6f703420e1748657eecc2e9fff9ce') {
        throw 'Expected hiddify-core v6.2.1'
    }
    go test -mod=readonly -trimpath -buildvcs=false -count=1 -v "$native\budget.go" "$native\budget_test.go"
    if ($LASTEXITCODE) { throw 'Go runtime memory tests failed.' }
    # Run the pure-Go helpers as a separate test package. Neither the test
    # fixture nor the test runner is linked into the loopback or device binary.
    Copy-Item -LiteralPath "$native\identity.go","$PSScriptRoot\identity_windows_test.go" -Destination $dest -Force
    go test -mod=readonly -trimpath -buildvcs=false -count=1 -v "$dest\identity.go" "$dest\identity_windows_test.go"
    if ($LASTEXITCODE) { throw 'Installation identity tests failed.' }
    Copy-Item -LiteralPath "$PSScriptRoot\filternet_windows_test.go" -Destination $dest -Force
    go test -mod=readonly -trimpath -buildvcs=false -count=1 -v "$dest\filternet.go" "$dest\filternet_windows_test.go"
    if ($LASTEXITCODE) { throw 'Report lifecycle tests failed.' }
    Copy-Item -LiteralPath "$native\owner_test.go" -Destination $dest -Force
    go test -mod=readonly -trimpath -buildvcs=false -count=1 -v "$dest\owner.go" "$dest\owner_test.go"
    if ($LASTEXITCODE) { throw 'Connection owner tests failed.' }
    Copy-Item -LiteralPath "$native\nat_test.go" -Destination $dest -Force
    go test -mod=readonly -trimpath -buildvcs=false -count=1 -v "$dest\nat.go" "$dest\nat_test.go"
    if ($LASTEXITCODE) { throw 'Kernel TUN counter tests failed.' }
    go test -mod=readonly -trimpath -buildvcs=false -ldflags '-checklinkname=0' -count=1 -v "$native\tun_receive.go" "$native\tun_receive_test.go"
    if ($LASTEXITCODE) { throw 'TUN receive tests failed.' }
    $tags = ((Get-Content Makefile | Where-Object { $_ -match '^CORE_TAGS=' }) -split '=')[1].Trim() + ',with_openvpn,with_sstp,with_masque'
    $overlay = & "$root\tools\Core-Overlay.ps1" -Core $core -OutDir $dest
    # sing-tun normally asks Windows to open a firewall exception at startup.
    # This fixture has no physical TUN and never needs inbound network access.
    $winPolicy = (Resolve-Path "$core\hiddify-sing-box\replace\sing-tun\stack_system_windows.go").Path
    $noPolicy = "$dest\stack_windows.go"
    [IO.File]::WriteAllText($noPolicy, @'
package tun

import (
    "errors"
    "golang.org/x/sys/windows"
)

const LoopbackWithoutFirewall = true
func fixWindowsFirewall() error { return nil }
func retryableListenError(err error) bool { return errors.Is(err, windows.WSAEADDRNOTAVAIL) }
'@, [Text.UTF8Encoding]::new($false))
    $testOverlay = Get-Content -LiteralPath $overlay -Raw | ConvertFrom-Json -AsHashtable
    $testOverlay.Replace[$winPolicy] = $noPolicy
    $testOverlay.Replace["$core\hiddify-sing-box\common\monitoring\ohos_passive_test.go"] = "$PSScriptRoot\monitoring\passive_test.go"
    [IO.File]::WriteAllText($overlay, ($testOverlay | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
    if (!$StacksOnly -and !$MemoryOnly) {
        # Run the fork's original local failure fixtures with our hooks compiled
        # in, then exercise the Harmony-specific path through the virtual TUN.
        go test -overlay $overlay -mod=readonly -trimpath -buildvcs=false -p=6 -ldflags '-checklinkname=0' -tags $tags `
            -run '^TestH_FailureCheck|^TestHarmonyPassiveMonitor$' -count=1 -timeout=90s github.com/sagernet/sing-box/common/monitoring
        if ($LASTEXITCODE) { throw 'Upstream failure checks failed.' }
        # Only the route tests need this additional overlay. The fork's
        # unrelated wake-pace fixture calls Unix Recvfrom(int) on Windows.
        $route = "$core\hiddify-sing-box\route"
        $testOverlay.Replace["$route\h_wake_pace_test.go"] = ''
        $testOverlay.Replace["$route\ohos_observer_test.go"] = "$PSScriptRoot\answerwatch\observer_test.go"
        $testOverlay.Replace["$route\rule\ohos_snapshot_test.go"] = "$PSScriptRoot\rulesnapshot\snapshot_test.go"
        $routeOverlay = "$dest\route-test-overlay.json"
        [IO.File]::WriteAllText($routeOverlay, ($testOverlay | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
        go test -overlay $routeOverlay -mod=readonly -trimpath -buildvcs=false -p=6 -ldflags '-checklinkname=0' -tags $tags `
            -run '^(TestH_DialObserver|TestHarmonyAnswerWatch|TestHarmonyRuleSnapshot)' -count=1 -timeout=60s `
            github.com/sagernet/sing-box/route github.com/sagernet/sing-box/route/rule
        if ($LASTEXITCODE) { throw 'First-byte observer or rule-set watcher checks failed.' }
    }
    go build -overlay $overlay -mod=readonly -trimpath -buildvcs=false -p=6 -ldflags '-checklinkname=0' -tags $tags -o "$dest\loopback.exe" @files
    if ($LASTEXITCODE) { throw 'Host test build failed.' }
    # A disposable root for local HTTPS in this one Go process only.
    $env:GODEBUG = 'x509usefallbackroots=1'
    $env:HIDDIFY_TEST_RULES = "$root\entry\src\main\resources\rawfile\hdy-rules"
    $env:HIDDIFY_TEST_COMPARE_RULES = $GeoComparisonDirectory
    if ($MemoryOnly) { & "$dest\loopback.exe" '-memory' }
    elseif ($StacksOnly) { & "$dest\loopback.exe" '-stacks' }
    else { & "$dest\loopback.exe" }
    if ($LASTEXITCODE) { throw "Loopback test failed ($LASTEXITCODE)." }
} finally {
    Pop-Location
}
