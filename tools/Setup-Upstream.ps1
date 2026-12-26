param([string]$FlutterHome, [switch]$Offline)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$config = Join-Path $root '.codex\config.toml'
if (!(Test-Path -LiteralPath $config)) { throw 'Run Setup-Harmony.ps1 first.' }
$text = Get-Content -LiteralPath $config -Raw
$hostTools = "$env:LOCALAPPDATA\HarmonyOS\Hiddify"
$go = "$hostTools\go\bin\go.exe"
$gopls = "$hostTools\bin\gopls.exe"
if (!(Test-Path -LiteralPath $go)) {
    if ($Offline) { throw 'Missing Go SDK' }
    New-Item -ItemType Directory -Force -Path $hostTools | Out-Null
    $zip = Join-Path $hostTools 'go1.27.5.windows-amd64.zip'
    Invoke-WebRequest 'https://dl.google.com/go/go1.27.5.windows-amd64.zip' -OutFile $zip
    if ((Get-FileHash $zip).Hash -ne 'd32fac0b088b92c35df5c230fd5e8a71f3b68c5196c5c53dd349cbcb989e1847') {
        throw 'Go SHA-256 mismatch'
    }
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $hostTools)
}
$env:Path = "$hostTools\go\bin;$hostTools\bin;$env:Path"
if (!(Test-Path -LiteralPath $gopls)) {
    if ($Offline) { throw 'Missing gopls' }
    $saved = $env:GOBIN
    try {
        $env:GOBIN = "$hostTools\bin"
        & $go install golang.org/x/tools/gopls@v0.25.0
        if ($LASTEXITCODE) { throw 'gopls installation failed' }
    } finally { $env:GOBIN = $saved }
}
& $go version
& $gopls version
if (!$FlutterHome) { $FlutterHome = Split-Path -Parent (Split-Path -Parent (Get-Command flutter.bat).Source) }
$dart = Join-Path $FlutterHome 'bin\cache\dart-sdk\bin\dart.exe'
& $dart mcp-server --version
if ($LASTEXITCODE) { throw 'Dart MCP unavailable' }

$dest = Join-Path $root '.agents\skills'
$paths = @('flutter-apply-architecture-best-practices', 'dart-run-static-analysis',
           'dart-resolve-package-conflicts', 'dart-setup-ffi-assets', 'dart-use-ffigen') |
    Where-Object { !(Test-Path -LiteralPath "$dest\$_\SKILL.md") } | ForEach-Object { "skills/$_" }
if ($paths) {
    if ($Offline) { throw "Missing skills: $paths" }
    $installer = "$HOME\.codex\skills\.system\skill-installer\scripts\install-skill-from-github.py"
    & python $installer --repo flutter/agent-plugins --ref 4525385100af3536abbe04230bcf2fea265ae56d --dest $dest --path $paths
    if ($LASTEXITCODE) { throw 'Flutter skill installation failed' }
}
$blocks = @()
if ($text -notmatch '(?m)^\[mcp_servers\.dart\]') {
    $blocks += @"
[mcp_servers.dart]
command = $(ConvertTo-Json -Compress $dart)
args = ["mcp-server", "--disable", "all", "--enable", "roots,analyze_files,lsp,read_package_uris"]
cwd = $(ConvertTo-Json -Compress $root)
startup_timeout_sec = 45
"@
}
if ($text -notmatch '(?m)^\[mcp_servers\.gopls\]') {
    $blocks += @"
[mcp_servers.gopls]
command = $(ConvertTo-Json -Compress $gopls)
args = ["mcp"]
cwd = $(ConvertTo-Json -Compress $root)
startup_timeout_sec = 45

[mcp_servers.gopls.env]
GOROOT = $(ConvertTo-Json -Compress "$hostTools\go")
PATH = $(ConvertTo-Json -Compress "$hostTools\go\bin;$env:SystemRoot\System32;$env:SystemRoot;$(Split-Path -Parent (Get-Command git.exe).Source)")
"@
}
foreach ($block in $blocks) {
    [IO.File]::AppendAllText($config, "`n$block`n", [Text.UTF8Encoding]::new($false))
}
