param([string]$StudioHome, [switch]$Check)
$ErrorActionPreference = 'Stop'
if (!$StudioHome) {
    $installs = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\DevEco Studio*',
                                  'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\DevEco Studio*' -ErrorAction SilentlyContinue
    $candidates = @($env:DEVECO_HOME, $env:DEVECO_PATH) +
        @($installs | Sort-Object DisplayVersion -Descending | Select-Object -ExpandProperty InstallLocation)
    $StudioHome = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath "$_\sdk\default\sdk-pkg.json") } |
        Select-Object -First 1
}
if (!$StudioHome) { throw 'DevEco Studio not found. Pass -StudioHome with the installation directory.' }
$studio = (Resolve-Path -LiteralPath $StudioHome).Path
$sdk = "$studio\sdk\default"
$native = "$sdk\openharmony\native"
$cli = "$env:LOCALAPPDATA\HarmonyOS\DevEcoCLI"
$bins = @("$studio\tools\node", "$studio\jbr\bin", "$studio\tools\ohpm\bin",
          "$studio\tools\hvigor\bin", "$sdk\openharmony\toolchains", $cli)
foreach ($file in @("$sdk\sdk-pkg.json", "$studio\tools\node\node.exe", "$studio\jbr\bin\java.exe",
                    "$native\build\cmake\ohos.toolchain.cmake", "$native\build-tools\cmake\bin\ninja.exe",
                    "$native\llvm\bin\clang.exe", "$sdk\openharmony\toolchains\hdc.exe")) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing DevEco component: $file" }
}
$env:DEVECO_HOME = $studio
$env:DEVECO_PATH = $studio
$env:DEVECO_SDK_HOME = "$studio\sdk"
$env:OHOS_NDK_HOME = $native
$env:JAVA_HOME = "$studio\jbr"
$env:NODE_HOME = "$studio\tools\node"
$env:Path = (($bins + ($env:Path.Split(';') | Where-Object { $_ -notin $bins })) -join ';')
if ($Check) {
    $info = (Get-Content -Raw -LiteralPath "$sdk\sdk-pkg.json" | ConvertFrom-Json).data
    Write-Output "Studio $studio | SDK $($info.version) $($info.releaseType) | API $($info.apiVersion)"
    foreach ($tool in 'node.exe', 'java.exe', 'ohpm.bat', 'hvigorw.bat', 'hdc.exe', 'devecocli.cmd') {
        $flag = if ($tool -in 'node.exe', 'java.exe', 'devecocli.cmd') { '--version' } else { '-v' }
        $result = @(& $tool $flag)
        if ($LASTEXITCODE -ne 0) { throw "$tool exited with $LASTEXITCODE" }
        Write-Output "$tool $($result[0])"
    }
}
