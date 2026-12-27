# Windows x64, with LLVM and MSVC headers/libraries. Link only the host
# fixture to Node's N-API exports. No device or network access is needed.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$out = Join-Path $root '.research\owner-bridge'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$compiler = (Get-Command clang++.exe).Source
$tool = (Get-Command llvm-dlltool.exe).Source
$node = (Get-Command node.exe).Source
& "$root\tools\harmonyos-windows\scripts\Use-DevEco.ps1"
$files = @("$root\entry\src\main\cpp\owner.cpp", "$PSScriptRoot\owner_bridge.cpp")
$symbols = foreach ($file in $files) {
    [regex]::Matches([IO.File]::ReadAllText($file), '\bnapi_[a-z0-9_]+(?=\()').Value
}
$imports = @('LIBRARY node.exe', 'EXPORTS') + @($symbols | Sort-Object -Unique)
[IO.File]::WriteAllLines("$out\node.def", $imports, [Text.Encoding]::ASCII)
& $tool -m i386:x86-64 -d "$out\node.def" -l "$out\node.lib"
if ($LASTEXITCODE) { throw 'Cannot prepare host N-API imports.' }
& $compiler -std=c++17 -Wall -Wextra -Werror -fuse-ld=lld -shared -DBUILDING_NODE_EXTENSION `
    -idirafter "$env:OHOS_NDK_HOME\sysroot\usr\include" @files "$out\node.lib" -o "$out\owner.node"
if ($LASTEXITCODE) { throw 'Cannot build owner bridge fixture.' }
& $node "$PSScriptRoot\owner_bridge.cjs" "$out\owner.node"
if ($LASTEXITCODE) { throw 'Owner bridge assertions failed.' }
