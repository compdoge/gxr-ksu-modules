# Build sfd.dex (gxr-display-off v2 SurfaceFlinger helper) from src\com\...
# Uses toolchain retained in this workspace (no downloads, nothing installed):
#   javac (JDK on PATH or JAVA_HOME) -> d8 (build-tools 34) -> ..\sfd.dex
# Usage: powershell -ExecutionPolicy Bypass -File src\build.ps1
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$BuildTools = $env:BUILD_TOOLS
if (-not $BuildTools) { $BuildTools = 'D:\prgraming\android\gxr\01-SteamLink\SteamLink-FaceTracking-Fix-20260721\tools\build-tools-34.0.0\android-14' }
$d8 = Join-Path $BuildTools 'd8.bat'
$androidJar = $env:ANDROID_JAR
if (-not $androidJar) { $androidJar = 'D:\prgraming\android\gxr\03-Headset-Root\gxr-bg-apk\app\sdk\android.jar' }
foreach ($t in @($d8, $androidJar)) { if (-not (Test-Path $t)) { throw "missing tool: $t" } }
$javac = (Get-Command javac -ErrorAction SilentlyContinue).Source
if (-not $javac -and $env:JAVA_HOME) { $javac = Join-Path $env:JAVA_HOME 'bin\javac.exe' }
if (-not $javac) { throw 'javac not found' }
$tmp = Join-Path $env:TEMP 'gxr-sfd-build'
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
$classes = Join-Path $tmp 'classes'
New-Item -ItemType Directory -Force -Path $classes | Out-Null
$sources = @(Get-ChildItem -Path $here -Recurse -Filter *.java | ForEach-Object { $_.FullName })
& $javac -encoding UTF-8 -nowarn -source 8 -target 8 -classpath $androidJar -d $classes @sources
if ($LASTEXITCODE -ne 0) { throw "javac failed" }
$classFiles = @(Get-ChildItem -Path $classes -Recurse -Filter *.class | ForEach-Object { $_.FullName })
& $d8 --lib $androidJar --min-api 29 --output $tmp @classFiles
if ($LASTEXITCODE -ne 0) { throw "d8 failed" }
$out = Join-Path (Split-Path $here -Parent) 'sfd.dex'
Copy-Item (Join-Path $tmp 'classes.dex') $out -Force
Remove-Item $tmp -Recurse -Force
Write-Host "built: $out ($((Get-Item $out).Length) bytes)"
