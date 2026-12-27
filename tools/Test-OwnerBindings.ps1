#requires -Version 7.0
# Isolate the transport. Every command uses a synthetic target and a stub HDC.
$ErrorActionPreference = 'Stop'
$main = 'com.sitkinyip.hiddify'
$pair = @('com.sitkinyip.hdyownera', 'com.sitkinyip.hdyownerb')
$sample = 'org.example.demo'
$identity = @($main) + $pair + @($sample)
$sync = Join-Path $PSScriptRoot 'Sync-OwnerBindings.ps1'

function hdc.exe {
    $global:LASTEXITCODE = 0
    if (($args -join ' ') -ceq 'list targets') { return 'fake-owner-test' }
    if ($args[0] -cne '-t' -or $args[1] -cne 'fake-owner-test') { throw 'Unexpected target.' }
    $command = $args[2..($args.Length - 1)] -join ' '
    if ($command -ceq 'shell date +%s%3N') {
        if ($case -eq 'clock') { return 'invalid' }
        return '1798439123123'
    }
    if ($command -cmatch '^shell bm dump -n ([a-z.]+)$') {
        $requested = $Matches[1]
        $index = [Array]::IndexOf($identity, $requested)
        if ($index -lt 0) { throw 'Unexpected bundle.' }
        $probe.Read.Add($requested)
        $uid = 10001 + $index
        $token = 20001 + $index
        if ($index -eq 2) {
            if ($case -eq 'duplicateUid') { $uid-- }
            if ($case -eq 'duplicateToken') { $token-- }
            if ($case -eq 'missingToken') { $token = $null }
            if ($case -eq 'wrongBundle') { $requested = 'org.example.another' }
            if ($case -eq 'parse') { return '{private-test-data' }
        }
        $app = @{ name = $requested; uid = $uid; accessTokenId = $token }
        if ($case -eq 'badUid') { $app.uid++ }
        $raw = @{ name = $requested; uid = $uid; applicationInfo = $app; unrelatedField = 'private-test-data' }
        return 'bundle:' + (ConvertTo-Json -InputObject $raw -Compress)
    }
    if ($command -cmatch '^file send -b ') {
        if ($args[5] -cne $main -or $args[7] -cnotmatch '^data/storage/el2/base/haps/entry/files/hdy-owner-1798439123123-[a-f0-9]{32}\.pending$') {
            throw 'Unexpected sandbox path.'
        }
        $probe.File = $args[6]
        $probe.Payload = Get-Content -Raw -LiteralPath $probe.File
        if ($case -eq 'transport') { return '[Fail] mocked' }
        return 'FileTransfer finish'
    }
    throw 'Unexpected HDC operation.'
}

function Test-OwnerPush([string]$case, [hashtable]$options, [switch]$Fails) {
    $probe = @{ Read = [Collections.Generic.List[string]]::new(); File = ''; Payload = '' }
    $message = ''
    try { $message = & $sync -Device fake-owner-test @options *>&1 | Out-String }
    catch {
        if (!$Fails) { throw }
        $message = $_.Exception.Message
        $Fails = $false
    }
    if ($Fails) { throw "Expected $case to fail." }
    if ($probe.File -and (Test-Path -LiteralPath $probe.File)) { throw "Temp file left after $case." }
    if ($message -match 'private-test-data|com\.sitkinyip|10002|20002|org\.example') { throw 'Sensitive output.' }
    if ($case -in @('pair', 'single', 'clear')) {
        $stored = ConvertFrom-Json -InputObject $probe.Payload
        $expected = switch ($case) { 'pair' { $pair }; 'single' { $sample }; 'clear' {} }
        if ($probe.Payload.Contains('private-test-data') -or $stored.version -ne 1 -or
            $stored.selfUid -ne 10001 -or $stored.selfTokenId -ne 20001 -or
            $stored.issuedAt -ne 1798439123123 -or $stored.bindings -isnot [array] -or
            ($stored.bindings.bundleName -join ',') -cne ($expected -join ',') -or
            ($probe.Read -join ',') -cne ((@($main) + @($expected | Where-Object { $_ })) -join ',')) {
            throw "Unexpected snapshot in $case."
        }
        foreach ($row in $stored.bindings) {
            $idx = [Array]::IndexOf($identity, $row.bundleName)
            if ($row.uid -ne (10001 + $idx) -or $row.accessTokenId -ne (20001 + $idx)) { throw 'Wrong identity.' }
        }
    } elseif ($case -ne 'transport' -and $probe.File) {
        throw "Unexpected transfer in $case."
    }
}

Test-OwnerPush pair @{ TestPair = $true }
Test-OwnerPush single @{ BundleName = @($sample) }
Test-OwnerPush clear @{ Clear = $true }
foreach ($scenario in 'clock', 'duplicateUid', 'duplicateToken', 'missingToken', 'wrongBundle', 'parse', 'badUid', 'transport') {
    Test-OwnerPush $scenario @{ TestPair = $true } -Fails
}
Test-OwnerPush self @{ BundleName = @($main) } -Fails
Test-OwnerPush duplicateName @{ BundleName = @($sample, $sample) } -Fails
Test-OwnerPush invalidName @{ BundleName = @('invalid/name') } -Fails
'Owner HDC tests passed: scoped reads, private transfer, clear, malformed identities and cleanup'
