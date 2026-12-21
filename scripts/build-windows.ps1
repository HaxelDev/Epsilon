# Use the existing Windows toolchain configuration to preserve local flags.
param(
    [string]$Hxml = "build-cpp.hxml",
    [string]$Executable = "bin/cpp/Epsilon.exe",
    [switch]$Stage
)
$ErrorActionPreference = "Stop"
Set-Location (Split-Path -Parent $PSScriptRoot)
if (!(Test-Path -LiteralPath $Hxml -PathType Leaf)) { throw "Missing $Hxml" }
if (!(Test-Path -LiteralPath "std" -PathType Container)) { throw "Missing std/" }

& haxe $Hxml
if ($LASTEXITCODE -ne 0) { throw "Haxe build failed ($LASTEXITCODE)" }

$Binary = (Resolve-Path -LiteralPath $Executable).Path
$Info = & $Binary platform
if ($LASTEXITCODE -ne 0) { throw "Could not inspect built runtime" }
$Info | Write-Output
$Match = $Info | Select-String -Pattern '^Target: (windows-(x64|arm64))$'
if (!$Match) { throw "Unexpected runtime target. Check HXCPP architecture flags." }
$Target = $Match.Matches[0].Groups[1].Value
$Destination = Join-Path "bin" $Target
New-Item -ItemType Directory -Force -Path $Destination | Out-Null
$Output = Join-Path $Destination "Epsilon.exe"
$FullOutput = [IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Output))
if ($Binary -ne $FullOutput) { Copy-Item -LiteralPath $Binary -Destination $Output -Force }
$Std = Join-Path $Destination "std"
New-Item -ItemType Directory -Force -Path $Std | Out-Null
Copy-Item -Path "std/*" -Destination $Std -Recurse -Force
if ($Stage) {
    $RuntimeDirectory = Join-Path "runtimes" $Target
    New-Item -ItemType Directory -Force -Path $RuntimeDirectory | Out-Null
    Copy-Item -LiteralPath $Output -Destination (Join-Path $RuntimeDirectory "Epsilon.exe") -Force
    Write-Output "Template: $RuntimeDirectory/Epsilon.exe"
}
Write-Output "Compiler: $Output"
