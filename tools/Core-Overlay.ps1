# Expose the pinned core's service checker in this build without modifying the checkout.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Core, [Parameter(Mandatory)][string]$OutDir)
$ErrorActionPreference = 'Stop'
$overlay = Join-Path $OutDir 'hdy-overlay.json'
$target = Join-Path $Core 'v2\hcore\ohos_metadata.go'
$source = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\metadata_hcore.go").Path
$mapping = @{ $target = $source }
$mapping["$Core\v2\config\ohos_rule_groups.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\rule_groups_config.go").Path
$mapping["$Core\v2\config\ohos_dns.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\dns_config.go").Path
$mapping["$Core\v2\config\ohos_inbounds.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\inbounds_config.go").Path
foreach ($name in 'route','network','log','fetch') {
    $mapping["$Core\v2\hcore\ohos_$name.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\${name}_hcore.go").Path
}
$mapping["$Core\hiddify-sing-box\common\monitoring\ohos_keeptop.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\keeptop_monitoring.go").Path
# The mobile scheduler supplies the ordinary pings. Hand only priority
# failure checks to the fork and suppress its unrelated IP/geolocation work.
$monitor = "$Core\hiddify-sing-box\common\monitoring"
$mapping["$monitor\ohos_health.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\health_monitoring.go").Path
$monitorSource = [IO.File]::ReadAllText("$monitor\outbound_monitoring.go")
$hooks = @{
    # :disabled is the port's explicit opt-out. Keep the registry and
    # selector observers, but neither a second scheduler nor on-demand
    # tests of that marker as if it were an actual URL.
    'type OutboundMonitoring struct {' = "type OutboundMonitoring struct {`n`tharmony *HarmonyHealth`n`tharmonyPassive bool"
    'm.urls.Store(&urls)' = 'm.urls.Store(&urls)' + "`n`t" + 'm.harmonyPassive = len(urls) == 1 && urls[0] == ":disabled"'
    'case adapter.StartStatePostStart:' = "case adapter.StartStatePostStart:`n`t`tif m.harmonyPassive { return nil }"
    'func (m *OutboundMonitoring) enqueueTask(task *testTask) bool {' = "func (m *OutboundMonitoring) enqueueTask(task *testTask) bool {`n`tif m.harmonyPassive { return false }"
    'go m.executeTask(task)' = "if m.harmony != nil { return m.harmony.dispatch(task) }`n`t`tgo m.executeTask(task)"
    'm.learnIpInfo(tag, out, known.IpInfo' = "if m.harmony != nil { return his, nil }`n`tm.learnIpInfo(tag, out, known.IpInfo"
    'done := make(chan struct{})' = "done := make(chan struct{})`n`tm.harmony.childStarted()"
    'defer close(done)' = "defer m.harmony.childDone()`n`t`tdefer close(done)"
}
foreach ($anchor in $hooks.Keys) {
    if ($monitorSource.IndexOf($anchor) -lt 0 -or $monitorSource.IndexOf($anchor) -ne $monitorSource.LastIndexOf($anchor)) {
        throw 'Review FailureCheck integration against the pinned monitoring source.'
    }
    $monitorSource = $monitorSource.Replace($anchor, $hooks[$anchor])
}
$generated = Join-Path $OutDir 'hdy-monitoring.go'
[IO.File]::WriteAllText($generated, $monitorSource, [Text.UTF8Encoding]::new($false))
$mapping["$monitor\outbound_monitoring.go"] = $generated
# A failed domain may only be checked through another node permitted
# by every application routing group that could have carried the flow.
$proof = "$monitor\h_failure_proof.go"
$proofSource = [IO.File]::ReadAllText($proof)
$anchor = 'if other == state || other.outbound.Type() == C.TypeDirect'
if ($proofSource.IndexOf($anchor) -lt 0 -or $proofSource.IndexOf($anchor) -ne $proofSource.LastIndexOf($anchor)) {
    throw 'Review allowed comparison paths against the pinned monitoring source.'
}
$insert = "if m.harmony != nil && !m.harmony.allowed(state.outbound.Tag(), tag) { continue }`n`t`t$anchor"
$proofSource = $proofSource.Replace($anchor, $insert)
# executeTask returns as soon as the session is cancelled. Join its
# asynchronous proof dials (including the losing comparison branches)
# before the platform closes the shared outbound transports.
foreach ($phase in 'proof','check') {
    $file = "$monitor\h_failure_$phase.go"
    $code = if ($phase -eq 'proof') { $proofSource } else { [IO.File]::ReadAllText($file) }
    if ($phase -eq 'check') {
        # No eligible peer means the fork will not set failureChecked.
        # Bound the failure set under its own lock until success or window
        # expiry. Still admit new known-good sites for independent proof.
        $anchor = 'failures.hosts[host] = failures.hosts[host] || known'
        if ($code.IndexOf($anchor) -lt 0 -or $code.IndexOf($anchor) -ne $code.LastIndexOf($anchor)) {
            throw 'Review the pinned failure window before changing the host limit.'
        }
        $guard = 'if m.harmony != nil && len(failures.hosts) >= check.failures && (!known || failures.hosts[host]) { failures.access.Unlock(); return }'
        $code = $code.Replace($anchor, "$guard`n`t$anchor")
    }
    $expected = if ($phase -eq 'proof') { 2 } else { 1 }
    $anchor = 'go func() {'
    if ([regex]::Matches($code, [regex]::Escape($anchor)).Count -ne $expected) {
        throw "Review the pinned monitoring $phase worker lifetime."
    }
    $code = $code.Replace($anchor, "m.harmony.childStarted(); go func() { defer m.harmony.childDone(); ")
    $generated = Join-Path $OutDir "hdy-failure-$phase.go"
    [IO.File]::WriteAllText($generated, $code, [Text.UTF8Encoding]::new($false))
    $mapping[$file] = $generated
}
# The upstream first-byte deadline keeps the entire connection context
# reachable for 6s, even on a successful short request. Retire it when
# observation ends. Read, write and termination may race on separate copies.
$observer = "$Core\hiddify-sing-box\route\h_dial_observer.go"
$observerSource = [IO.File]::ReadAllText($observer)
$startTimer = @'
if !w.answered.Load() && !w.over.Load() {
				w.answerTimer.Store(time.AfterFunc(hAnswerWait, w.stillSilent))
				// The reply or EOF may have won just before Store.
				if w.answered.Load() || w.over.Load() {
					w.stopAnswerTimer()
				}
			}
'@
$stopTimer = @'
func (w *hAnswerWatch) stopAnswerTimer() {
	if timer := w.answerTimer.Swap(nil); timer != nil {
		timer.Stop()
	}
}

'@
$observerHooks = @{
    'type hAnswerWatch struct {' = "type hAnswerWatch struct {`n`tanswerTimer atomic.Pointer[time.Timer]"
    'time.AfterFunc(hAnswerWait, w.stillSilent)' = $startTimer
    'w.m.hObserveDial(w.this, w.metadata, nil)' = "w.stopAnswerTimer()`n`t`tw.m.hObserveDial(w.this, w.metadata, nil)"
    'func (w *hAnswerWatch) stillSilent() {' = "$stopTimer`nfunc (w *hAnswerWatch) stillSilent() {`n`tw.answerTimer.Store(nil)"
    'func (w *hAnswerWatch) downloadEnded(err error, appEnded bool) {' =
        "func (w *hAnswerWatch) downloadEnded(err error, appEnded bool) {`n`tif w != nil {`n`t`tdefer w.stopAnswerTimer()`n`t}"
}
foreach ($anchor in $observerHooks.Keys) {
    if ($observerSource.IndexOf($anchor) -lt 0 -or $observerSource.IndexOf($anchor) -ne $observerSource.LastIndexOf($anchor)) {
        throw 'Review the pinned first-byte observer before adjusting timer ownership.'
    }
    $observerSource = $observerSource.Replace($anchor, $observerHooks[$anchor])
}
$generated = Join-Path $OutDir 'hdy-dial-observer.go'
[IO.File]::WriteAllText($generated, $observerSource, [Text.UTF8Encoding]::new($false))
$mapping[$observer] = $generated
# ArkTS replaces the active policy on updates. The binary copies made by
# routing.go:ruleSnapshot are immutable until their owning context ends.
# Keep the initial load, mutable local watchers and remote updater intact.
$rule = "$Core\hiddify-sing-box\route\rule"
$updater = "$rule\rule_set_updater.go"
$updaterSource = [IO.File]::ReadAllText($updater)
$anchor = 'if typedRuleSet.path != "" {'
if ($updaterSource.IndexOf($anchor) -lt 0 -or $updaterSource.IndexOf($anchor) -ne $updaterSource.LastIndexOf($anchor)) {
    throw 'Review local rule-set watcher selection against the pinned source.'
}
$generated = Join-Path $OutDir 'hdy-rule-set-updater.go'
$selection = 'if typedRuleSet.path != "" && !typedRuleSet.harmonySnapshot() {'
[IO.File]::WriteAllText($generated, $updaterSource.Replace($anchor, $selection), [Text.UTF8Encoding]::new($false))
$mapping[$updater] = $generated
$mapping["$rule\ohos_snapshot.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\snapshot_rule.go").Path
# Only the system stack's private TCP forwarders need a route back into
# the protected process's VPN. The mixed stack shares these two listeners.
$tun = Join-Path $Core 'hiddify-sing-box\replace\sing-tun'
$system = Join-Path $tun 'stack_system.go'
$systemSource = [IO.File]::ReadAllText($system)
$anchor = 's.listenConfig = listener //H'
if ($systemSource.IndexOf($anchor) -lt 0 -or $systemSource.IndexOf($anchor) -ne $systemSource.LastIndexOf($anchor)) {
    throw 'Review system TCP forwarder against the pinned source.'
}
$generated = Join-Path $OutDir 'hdy-stack-system.go'
$insert = "bindHarmonyListener(&listener, s.tun)`n`t$anchor"
[IO.File]::WriteAllText($generated, $systemSource.Replace($anchor, $insert), [Text.UTF8Encoding]::new($false))
$mapping[$system] = $generated
$mapping["$tun\ohos_listener.go"] = (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\listener_tun.go").Path
# HarmonyOS supports client endpoints only. Use sing-box's client UDP
# transport over the same dialer as other protocols, including detours.
# Exercise that exact path in the Windows integration build as well.
$wg = Join-Path $Core 'hiddify-sing-box\transport\wireguard\endpoint.go'
$wgSource = [IO.File]::ReadAllText($wg)
$anchor = 'udpListener, isUDPListener := common.Cast[dialer.UDPListener](e.options.Dialer)'
if ($wgSource.IndexOf($anchor) -lt 0 -or $wgSource.IndexOf($anchor) -ne $wgSource.LastIndexOf($anchor)) {
    throw 'Review WireGuard transport against the pinned source.'
}
$wgGenerated = Join-Path $OutDir 'hdy-wg-endpoint.go'
$wgClient = "$anchor`n`tif e.options.ListenPort == 0 {`n`t`tisUDPListener = false`n`t}"
[IO.File]::WriteAllText($wgGenerated, $wgSource.Replace($anchor, $wgClient), [Text.UTF8Encoding]::new($false))
$mapping[$wg] = $wgGenerated
# Let the pinned implementation obtain X25519 agreement from HUKS. Leave
# its wire formats, password paths, authentication and KDFs unchanged.
$secret = "$Core\hiddify-sing-box\hiddify\secret"
$mapping["$secret\ohos_agreement.go"] =
    (Resolve-Path -LiteralPath "$PSScriptRoot\..\native\overlay\agreement_secret.go").Path
foreach ($file in 'secret','envelope') {
    $path = "$secret\$file.go"
    $source = [IO.File]::ReadAllText($path)
    $fn = if ($file -eq 'secret') { 'contentKey' } else { 'envelopeKey' }
    $edits = @{ "func $fn(priv *ecdh.PrivateKey," = "func $fn(priv HarmonyAgreement," }
    if ($file -eq 'secret') {
        $edits['func appPrivateKey() (*ecdh.PrivateKey, error) {'] =
            'func appPrivateKey() (HarmonyAgreement, error) { if HarmonyRecipient != nil { return HarmonyRecipient() }'
    }
    foreach ($anchor in $edits.Keys) {
        if ($source.IndexOf($anchor) -lt 0 -or $source.IndexOf($anchor) -ne $source.LastIndexOf($anchor)) {
            throw 'Review config key provider against the pinned source.'
        }
        $source = $source.Replace($anchor, $edits[$anchor])
    }
    $generated = Join-Path $OutDir "hdy-$file.go"
    [IO.File]::WriteAllText($generated, $source, [Text.UTF8Encoding]::new($false))
    $mapping[$path] = $generated
}
$body = @{ Replace = $mapping } | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText($overlay, $body, [Text.UTF8Encoding]::new($false))
$overlay
