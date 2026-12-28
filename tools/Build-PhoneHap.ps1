#requires -Version 7.0
# Build the community download. Debug builds retain emulator support.
[CmdletBinding()]
param([string]$VerifyOnly)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath "$PSScriptRoot\..").Path
if ($VerifyOnly) {
    $file = Get-Item -LiteralPath $VerifyOnly
} else {
    & "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1"
    $core = "$root\entry\libs\arm64-v8a\libhdygo.so"
    if (!(Test-Path -LiteralPath $core -PathType Leaf)) {
        throw '缺少手机核心，请先运行 pwsh -NoProfile -File .\tools\Build-Core.ps1 -Target arm64'
    }
    Push-Location -LiteralPath $root
    try {
        # Keep compression specific to sideloads. AppGallery and local debug
        # builds can use the platform's default native library packaging.
        hvigorw.bat --mode module -p product=default -p module=entry@default -p buildMode=release --config properties.ohos.pack.compressLevel=ultimate assembleHap
        if ($LASTEXITCODE) { throw '手机发布包构建失败。' }
        $file = Get-Item -LiteralPath 'entry\build\default\outputs\default\entry-default-unsigned.hap'
    } finally {
        Pop-Location
    }
}

# abiFilters selects CMake targets. Standalone libraries in entry/libs
# also need nativeLib.filter.excludes. Check the actual archive after both.
$zip = [IO.Compression.ZipFile]::OpenRead($file.FullName)
try {
    $reader = [IO.StreamReader]::new($zip.GetEntry('module.json').Open())
    try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json }
    finally { $reader.Dispose() }
    if ($manifest.app.bundleName -cne 'com.sitkinyip.hiddify' -or $manifest.module.name -cne 'entry' -or
        $manifest.app.debug -isnot [bool] -or $manifest.app.debug -or !$manifest.module.compressNativeLibs) {
        throw '需要已压缩原生库的 Hiddify Release 包。请检查构建参数和缓存。'
    }
    $libs = @($zip.Entries | Where-Object FullName -Like 'libs/*' | Where-Object Name)
    $expected = @('libc++_shared.so','libhdygo.so','libhiddify.so') | ForEach-Object { "libs/arm64-v8a/$_" }
    if (!$libs -or (Compare-Object $expected $libs.FullName -CaseSensitive)) {
        throw '原生库清单与 ARM64 手机包不符，请检查预编译库和筛选规则。'
    }
    if ($libs | Where-Object { $_.CompressedLength -ge $_.Length }) { throw '存在未压缩的原生库。' }
    if ($zip.Entries.FullName -match '(?i)(^|/)(\.?routing-icons|ohosTest|\.sign|\.research)/|(\.p12|\.p7b|\.key|\.map|sourceMaps\.map)$') {
        throw '包中有本机或调试文件，请检查打包输入。'
    }
} finally {
    $zip.Dispose()
}
Write-Output ('ARM64 v{0} | {1:N2} MB | {2}' -f $manifest.app.versionName, ($file.Length / 1000000), $file.FullName)
Write-Output ('SHA-256 ' + (Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant())
