param([string]$StudioHome, [switch]$Offline, [switch]$AllSkills)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1" -StudioHome $StudioHome
$prefix = "$env:LOCALAPPDATA\HarmonyOS\DevEcoCLI"
$cli = "$prefix\node_modules\@deveco\deveco-cli\dist\cli.js"
if (!(Test-Path -LiteralPath $cli) -or !(Test-Path -LiteralPath "$prefix\deveco.cmd")) {
    if ($Offline) { throw 'DevEco CLI and DevEco Code must already be installed in offline mode.' }
    & npm.cmd install --global --prefix $prefix '@deveco/deveco-cli@1.3.1-stable' '@deveco/deveco-code@0.3.1-stable' --registry=https://registry.npmjs.org/ --no-audit --no-fund
    if ($LASTEXITCODE) { throw 'DevEco npm installation failed' }
}
$skills = "$HOME\.agents\skills"
if (!(Test-Path -LiteralPath "$skills\deveco-cli\SKILL.md")) {
    & devecocli.cmd init --skill --path $skills
    if ($LASTEXITCODE) { throw 'DevEco CLI skill installation failed' }
}
$options = @('--cache-all')
if ($Offline) { $options += '--offline' }
if ($AllSkills) { $options += '--all' }
& python "$PSScriptRoot\restore-skills.py" @options
if ($LASTEXITCODE) { throw 'Skill verification failed' }

# The stdio launcher uses absolute paths so a GUI client can run without inheriting PATH.
$config = Join-Path $root '.codex\config.toml'
if (!(Test-Path -LiteralPath $config)) {
    New-Item -ItemType Directory -Force -Path (Split-Path $config) | Out-Null
    $settings = @"
[mcp_servers.deveco-mcp]
command = $(ConvertTo-Json -Compress "$env:NODE_HOME\node.exe")
args = [$(ConvertTo-Json -Compress $cli), "serve", "mcp"]
cwd = $(ConvertTo-Json -Compress $root)
startup_timeout_sec = 45
tool_timeout_sec = 120

[mcp_servers.deveco-mcp.env]
PROJECT_PATH = $(ConvertTo-Json -Compress $root)
DEVECO_PATH = $(ConvertTo-Json -Compress $env:DEVECO_PATH)
DEVECO_SDK_HOME = $(ConvertTo-Json -Compress $env:DEVECO_SDK_HOME)
JAVA_HOME = $(ConvertTo-Json -Compress $env:JAVA_HOME)
DEVECO_CLI_DISABLE_TELEMETRY = "1"
"@
    [IO.File]::WriteAllText($config, $settings, [Text.UTF8Encoding]::new($false))
} else {
    Write-Output "Preserving existing $config"
}
Push-Location $root
try {
    $knowledge = 'https://connect-api.cloud.huawei.com/api/developerknowledge/mcp'
    $servers = & codex mcp list --json | ConvertFrom-Json
    if ($LASTEXITCODE) { throw 'Cannot read Codex MCP servers' }
    $existing = $servers | Where-Object name -eq 'harmonyos_developer_knowledge'
    if (!$existing) {
        & codex mcp add harmonyos_developer_knowledge --url $knowledge
        if ($LASTEXITCODE) { throw 'Cannot register HarmonyOS knowledge MCP' }
    } elseif (!$existing.enabled -or $existing.transport.url -ne $knowledge) {
        throw 'Review existing harmonyos_developer_knowledge MCP configuration.'
    }
    $local = $servers | Where-Object name -eq 'deveco-mcp'
    if (!$local.enabled -or $local.transport.env.PROJECT_PATH -ne $root) {
        throw "Check project trust and the deveco-mcp section in $config"
    }
} finally {
    Pop-Location
}
& "$PSScriptRoot\harmonyos-windows\scripts\Use-DevEco.ps1" -Check
