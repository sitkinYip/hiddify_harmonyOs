# Run in a new PowerShell process. The probe never connects to a device.
[CmdletBinding()]
param(
    [ValidateSet('host', 'arm64', 'amd64')][string]$Target = 'arm64',
    [string]$Core,
    [string]$GoRoot,
    [switch]$OpenHarmony
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
if (!$Core) { $Core = "$root\upstream\hiddify-core-v6.2.1" }
$Core = (Resolve-Path -LiteralPath $Core).Path
if (!$GoRoot) {
    $GoRoot = "$env:LOCALAPPDATA\HarmonyOS\Hiddify\go"
    if (!(Test-Path -LiteralPath "$GoRoot\bin\go.exe")) { $GoRoot = go env GOROOT }
}
$GoRoot = (Resolve-Path -LiteralPath $GoRoot).Path
if (!(Test-Path -LiteralPath "$GoRoot\bin\go.exe")) { throw "Go not found in $GoRoot" }
if ($OpenHarmony -and $Target -eq 'host') { throw 'Use -OpenHarmony with arm64 or amd64.' }

$env:GOROOT = $GoRoot
$env:Path = "$GoRoot\bin;$env:Path"
$env:GOENV = 'off'
$env:GOWORK = 'off'
$env:GOTOOLCHAIN = 'local'
$env:GOFLAGS = ''
$env:GOOS = 'windows'
$env:GOARCH = 'amd64'
$env:CGO_ENABLED = '0'

Push-Location -LiteralPath $Core
try {
    $commit = git rev-parse HEAD
    if ($LASTEXITCODE) { throw 'Expected a hiddify-core checkout.' }
    $modules = git submodule status --recursive
    if ($LASTEXITCODE -or !$modules -or ($modules -match '^[-+U]')) {
        throw 'Check pinned submodules with git submodule status --recursive.'
    }
    $tagLine = Get-Content Makefile | Where-Object { $_ -match '^CORE_TAGS=' }
    if (!$tagLine -or $tagLine -notmatch '^CORE_TAGS=[a-zA-Z0-9_,]+$') {
        throw 'Review CORE_TAGS in the upstream Makefile.'
    }
    $tags = $tagLine.Split('=')[1]
    $flags = @('-mod=readonly', '-trimpath', '-buildvcs=false', '-p=8', '-tags', $tags)
    Write-Output "Core $commit | $(go version) | $tags"
    if ($Target -eq 'host') {
        go run @flags -ldflags '-checklinkname=0' "$PSScriptRoot\offline.go"
        if ($LASTEXITCODE) { throw 'Windows offline probe failed.' }
        return
    }

    & "$root\tools\harmonyos-windows\scripts\Use-DevEco.ps1"
    $ndk = $env:OHOS_NDK_HOME
    $llvm = "$ndk\llvm\bin"
    $env:Path = "$llvm;$env:Path"
    $triple = if ($Target -eq 'arm64') { 'aarch64-linux-ohos' } else { 'x86_64-linux-ohos' }
    $env:GOOS = if ($OpenHarmony) { 'openharmony' } else { 'linux' }
    $env:GOARCH = $Target
    $env:CGO_ENABLED = '1'
    $compilerFlags = "--target=$triple `"--sysroot=$ndk\sysroot`" -D__MUSL__"
    $env:CC = "clang.exe $compilerFlags"
    $env:CXX = "clang++.exe $compilerFlags"
    $env:CGO_CFLAGS = '-O2 -g0'
    $env:CGO_CXXFLAGS = $env:CGO_CFLAGS
    $env:CGO_LDFLAGS = '-O2 -g0 -Wl,-z,max-page-size=16384'
    $out = "$root\.research\probe\$($commit.Substring(0,12))\$env:GOOS-$Target"
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $lib = "$out\libcoreprobe.so"
    # Keep symbols for static checks. Use only the core tag set, without optional extras.
    go build @flags -ldflags '-w -checklinkname=0' -buildmode=c-shared -o $lib `
        "$PSScriptRoot\offline.go" "$PSScriptRoot\export.go"
    if ($LASTEXITCODE) { throw "Core link failed for $env:GOOS/$Target." }
    clang.exe "--target=$triple" "--sysroot=$ndk\sysroot" -D__MUSL__ -fPIE -pie -pthread `
        "$PSScriptRoot\load.c" -ldl -o "$out\load"
    if ($LASTEXITCODE) { throw 'NDK loader build failed.' }
    $elf = llvm-readelf.exe -h -d --dyn-syms $lib
    if ($LASTEXITCODE -or !($elf -match '\bProbeCore$')) { throw 'Missing C entry point.' }
    $elf | Where-Object { $_ -match 'Machine:|NEEDED|STATIC_TLS|\bProbeCore$' }
    $symbols = llvm-nm.exe --defined-only $lib | Select-String 'platform/ffi\.(Start|Stop|SetupWithPlatform)$'
    if ($LASTEXITCODE -or @($symbols).Count -lt 3) { throw 'Missing service symbols.' }
    $symbols | ForEach-Object { $_.Line }
    llvm-readelf.exe -r $lib | Select-String 'TLS|TPOFF' | ForEach-Object { $_.Line }
    if ($LASTEXITCODE) { throw 'Could not read ELF relocations.' }
    Write-Output "Built $lib ($((Get-Item $lib).Length) bytes). Device execution pending."
} finally {
    Pop-Location
}
