# Exercise only the local x86_64 emulator selected by its DevEco name.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Emulator,
    [ValidateSet('openharmony', 'linux')][string]$Toolchain = 'openharmony'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
& "$root\tools\harmonyos-windows\scripts\Use-DevEco.ps1"
$dir = "$root\.research\probe\bb574df75ae6\$Toolchain-amd64"
foreach ($file in 'load', 'libcoreprobe.so') {
    if (!(Test-Path -LiteralPath "$dir\$file" -PathType Leaf)) { throw "Missing $dir\$file" }
}
$devices = devecocli.cmd emulator list --format json | ConvertFrom-Json
$selected = @($devices | Where-Object { $_.name -eq $Emulator -and $_.status -eq 'running' })
if ($selected.Count -ne 1 -or $selected[0].serial -notmatch '^127\.0\.0\.1:\d+$') {
    throw 'Select one running local emulator with a ready HDC connection.'
}
$serial = $selected[0].serial
$cpu = (hdc.exe -t $serial shell uname -m | Out-String).Trim()
if ($cpu -ne 'x86_64') { throw "Expected x86_64. Found $cpu" }

$remote = "/data/local/tmp/hiddify_$([guid]::NewGuid().ToString('N'))"
$created = hdc.exe -t $serial shell "mkdir $remote && echo DIR_CREATED" | Out-String
if ($created -notmatch 'DIR_CREATED') { throw "Cannot create $remote on $Emulator." }
try {
    foreach ($file in 'load', 'libcoreprobe.so') {
        hdc.exe -t $serial file send "$dir\$file" "$remote/$file"
        if ($LASTEXITCODE) { throw "HDC failed to send $file." }
    }
    $result = hdc.exe -t $serial shell "chmod 700 $remote/load && $remote/load $remote/libcoreprobe.so --repeat; echo exit=`$?" 2>&1 | Out-String
    Write-Output $result
    if ($result -notmatch 'ProbeCore=42\b' -or $result -notmatch 'Concurrent calls passed: 20/20\b' -or
        $result -notmatch 'exit=0\s*$') {
        throw "Offline probe failed for $Toolchain/amd64."
    }
} finally {
    $removed = hdc.exe -t $serial shell "rm -f $remote/load $remote/libcoreprobe.so && rmdir $remote && echo DIR_REMOVED" | Out-String
    if ($removed -notmatch 'DIR_REMOVED') { Write-Warning "Verify cleanup of $remote on $Emulator." }
}
