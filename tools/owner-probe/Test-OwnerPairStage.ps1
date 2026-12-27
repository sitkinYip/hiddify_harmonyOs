# Synthetic IDs only. No signing, installation or device access.
$ErrorActionPreference = 'Stop'
$stage = Join-Path $PSScriptRoot 'Stage-OwnerPair.ps1'
foreach ($invalid in @(
    @{}, @{ClientAUid='11'}, @{ClientAUid='1'; ClientBUid='1'},
    @{ClientAUid='-1'; ClientBUid='2'}, @{ClientAUid='1.5'; ClientBUid='2'},
    @{ClientAUid='0'; ClientBUid='1'}, @{ClientAUid='2147483648'; ClientBUid='2'},
    @{ClientAUid='2'; ClientBUid='1;'}, @{ClientAUid="2`n"; ClientBUid='1'},
    @{ClientsOnly=$true; ObserverOnly=$true}, @{ClientsOnly=$true; ClientAUid='1'}
)) {
    $rejected = $false
    try {
        $null = & $stage @invalid
    } catch {
        if ($_.Exception.Message -notmatch '^(Use -ClientsOnly|Pass two verified|The two clients)') { throw }
        $rejected = $true
    }
    if (!$rejected) { throw 'Unexpectedly accepted invalid options.' }
}
$clients = @(& $stage -ClientsOnly)
$observer = & $stage -ObserverOnly -ClientAUid 11000 -ClientBUid 11001
if (($clients.Role -join ',') -ne 'a,b' -or $observer.Role -ne 'vpn') {
    throw 'Incorrect split of observer and client projects.'
}
foreach ($p in $clients + $observer) {
    $isObserver = $p.Role -eq 'vpn'
    $app = Get-Content -Raw -LiteralPath (Join-Path $p.Project 'AppScope/app.json5') | ConvertFrom-Json
    $module = Get-Content -Raw -LiteralPath (Join-Path $p.Project 'entry/src/main/module.json5') | ConvertFrom-Json
    $uids = Join-Path $p.Project 'entry/src/main/ets/ExpectedOwners.ets'
    if ($app.app.bundleName -ne ('com.sitkinyip.hdyowner' + $p.Role) -or
        [bool]$module.module.extensionAbilities -ne $isObserver -or
        (Test-Path -LiteralPath $uids) -ne $isObserver) {
        throw 'Project identity, privileges or local fixture placement incorrect.'
    }
    if ($isObserver -and (Get-Content -Raw -LiteralPath $uids) -notmatch '\[11000, 11001\]') {
        throw 'Incorrect client UID order.'
    }
}
Write-Output 'PASS invalid fixture rejection, distinct application identities and isolated observer UIDs'
