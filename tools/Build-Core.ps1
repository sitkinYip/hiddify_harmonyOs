# Build the pinned Go shared libraries before the DevEco/Hvigor build.
[CmdletBinding()]
param(
    [ValidateSet('arm64', 'amd64', 'both')][string]$Target = 'both',
    [string]$GoRoot,
    [string]$Core
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
if (!$Core) { $Core = "$root\upstream\hiddify-core-v6.2.1" }
if (!$GoRoot) { $GoRoot = "$root\.research\go1273-src" }
if (!(Test-Path "$GoRoot\bin\go.exe") -or !(Test-Path "$Core\go.mod")) {
    throw 'Missing OpenHarmony Go or Hiddify Core. See tools/go-ohos-probe/README.md.'
}
$Core = (Resolve-Path -LiteralPath $Core).Path
$env:GOROOT = (Resolve-Path -LiteralPath $GoRoot).Path
& "$root\tools\harmonyos-windows\scripts\Use-DevEco.ps1"
$ndk = $env:OHOS_NDK_HOME
$env:Path = "$env:GOROOT\bin;$ndk\llvm\bin;$env:Path"
$env:GOENV = 'off'
$env:GOWORK = 'off'
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
$env:GOOS = 'openharmony'
$env:CGO_ENABLED = '1'
$env:CGO_CFLAGS = '-O2 -g0'
$env:CGO_CXXFLAGS = $env:CGO_CFLAGS
$env:CGO_LDFLAGS = '-O2 -g0 -Wl,-z,max-page-size=16384'
$sources = @(Get-ChildItem "$root\native\go\*.go" -File -Exclude '*_test.go' | Sort-Object Name |
    Select-Object -ExpandProperty FullName)
$arches = if ($Target -eq 'both') { 'arm64', 'amd64' } else { $Target }
if (!(Test-Path -LiteralPath "$root\build-profile.json5")) {
    Copy-Item -LiteralPath "$root\build-profile.template.json5" -Destination "$root\build-profile.json5"
}
Push-Location -LiteralPath $Core
try {
    $coreRevision = git rev-parse HEAD
    if ($coreRevision -ne 'bb574df75ae6f703420e1748657eecc2e9fff9ce') {
        throw 'Expected hiddify-core v6.2.1.'
    }
    $modules = git submodule status --recursive
    if ($LASTEXITCODE -or !$modules -or ($modules -match '^[-+U]')) { throw 'Check pinned submodules.' }
    $tagLine = Get-Content Makefile | Where-Object { $_ -match '^CORE_TAGS=' }
    if (!$tagLine -or $tagLine -notmatch '^CORE_TAGS=[a-zA-Z0-9_,]+$') { throw 'Check CORE_TAGS.' }
    $tags = $tagLine.Split('=')[1] + ',with_openvpn,with_sstp,with_masque'
    foreach ($arch in $arches) {
        $env:GOARCH = $arch
        $abi = if ($arch -eq 'arm64') { 'arm64-v8a' } else { 'x86_64' }
        $triple = if ($arch -eq 'arm64') { 'aarch64-linux-ohos' } else { 'x86_64-linux-ohos' }
        $flags = "--target=$triple `"--sysroot=$ndk\sysroot`" -D__MUSL__"
        $env:CC = "clang.exe $flags"
        $env:CXX = "clang++.exe $flags"
        $out = "$root\.research\native\$abi"
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        $library = "$out\libhdygo.so"
        $overlay = & "$root\tools\Core-Overlay.ps1" -Core $Core -OutDir $out
        go build -overlay $overlay -mod=readonly -trimpath -buildvcs=false -p=8 -tags $tags -buildmode=c-shared `
            -ldflags "-s -w -X main.coreRevision=v6.2.1@$coreRevision -checklinkname=0 -extldflags=-Wl,-soname,libhdygo.so" -o $library @sources
        if ($LASTEXITCODE) { throw "Go build failed for $abi" }
        $symbols = llvm-nm.exe -D --defined-only -j $library
        $required = @('HdyCheck','HdyStart','HdyStop','HdyParse','HdyFree','HdyConnect','HdyStats','HdyHasReply',
            'HdyCommand','HdyConnectWithOptions','HdyValidateRules','HdyUnlock','HdySeed','HdyHostID','HdyDigest')
        if ($LASTEXITCODE -or @($required | Where-Object { $_ -cnotin $symbols }).Count) {
            throw "Missing Go entry points for $abi"
        }
        $tls = llvm-readelf.exe -r $library | Select-String 'TLSDESC|TLS_TPREL|TPOFF64'
        if ($LASTEXITCODE -or !($tls -match 'TLSDESC') -or ($tls -match 'TLS_TPREL|TPOFF64')) {
            throw "Expected dynamic TLS in $abi"
        }
        New-Item -ItemType Directory -Force -Path "$root\entry\libs\$abi" | Out-Null
        Copy-Item -LiteralPath $library -Destination "$root\entry\libs\$abi\libhdygo.so" -Force
        Write-Output "Built $abi libhdygo.so ($((Get-Item $library).Length) bytes)"
    }
} finally {
    Pop-Location
}
