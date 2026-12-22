# Rebuilds app/android/app/libs/tailbridge.aar from mobile/tailbridge.
#
# The committed AAR is a build product, not source. Whenever anything under
# mobile/tailbridge changes, run this script so the AAR and the Go sources stay
# in sync; the Kotlin layer links against the AAR, so a stale AAR silently
# ships old Go behaviour.
#
# Usage:
#   pwsh -File mobile/tailbridge/scripts/build-aar.ps1
#
# Environment:
#   ANDROID_HOME / ANDROID_NDK_HOME  Android SDK and NDK (required by gomobile).
#   GOBIN                            Where gomobile/gobind are installed.
#                                    Defaults to $env:USERPROFILE\go\bin.
#
# Prerequisites: Go (the version in go.mod or newer), an Android NDK, and
# gomobile/gobind built from the same golang.org/x/mobile revision that go.mod
# pins. Install them once with:
#
#   $rev = (go list -m -f '{{.Version}}' golang.org/x/mobile)
#   go install "golang.org/x/mobile/cmd/gomobile@$rev"
#   go install "golang.org/x/mobile/cmd/gobind@$rev"
#
# gomobile runs `go mod tidy` inside the module, so it needs either network
# access to a module proxy or a fully populated module cache (GOFLAGS=-mod=mod
# plus GOPROXY=off works offline once the cache is warm).

[CmdletBinding()]
param(
    # Android API level the AAR is built against. Must stay <= the app's minSdk
    # (31); the committed AAR uses 26.
    [int]$AndroidApi = 26,
    [string]$Target = 'android/arm64'
)

$ErrorActionPreference = 'Stop'

$moduleDir = Split-Path -Parent $PSScriptRoot          # mobile/tailbridge
$repoRoot = Split-Path -Parent (Split-Path -Parent $moduleDir)
$output = Join-Path $repoRoot 'app/android/app/libs/tailbridge.aar'

if (-not $env:GOBIN) { $env:GOBIN = Join-Path $env:USERPROFILE 'go\bin' }
$gomobile = Join-Path $env:GOBIN 'gomobile.exe'
if (-not (Test-Path $gomobile)) {
    $gomobile = Join-Path $env:GOBIN 'gomobile'
}
if (-not (Test-Path $gomobile)) {
    throw "gomobile not found in $env:GOBIN. See the header of this script for install instructions."
}

if (-not $env:ANDROID_HOME -and $env:ANDROID_SDK_ROOT) { $env:ANDROID_HOME = $env:ANDROID_SDK_ROOT }
if (-not $env:ANDROID_HOME) { throw 'ANDROID_HOME (or ANDROID_SDK_ROOT) must point at the Android SDK.' }
if (-not $env:ANDROID_NDK_HOME) {
    $ndkRoot = Join-Path $env:ANDROID_HOME 'ndk'
    if (Test-Path $ndkRoot) {
        $latest = Get-ChildItem $ndkRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
        if ($latest) { $env:ANDROID_NDK_HOME = $latest.FullName }
    }
}
if (-not $env:ANDROID_NDK_HOME) { throw 'ANDROID_NDK_HOME must point at an Android NDK.' }

Write-Host "gomobile : $gomobile"
Write-Host "module   : $moduleDir"
Write-Host "ndk      : $env:ANDROID_NDK_HOME"
Write-Host "output   : $output"

Push-Location $moduleDir
try {
    & $gomobile bind `
        "-target=$Target" `
        "-androidapi=$AndroidApi" `
        -trimpath `
        "-ldflags=-s -w" `
        -javapkg app.tailphone `
        "-o=$output" `
        ./gomobile
    if ($LASTEXITCODE -ne 0) { throw "gomobile bind failed with exit code $LASTEXITCODE" }
}
finally {
    Pop-Location
}

# gomobile also writes <name>-sources.jar next to the AAR. It is an IDE helper,
# not part of the shipped artifact, and it is not committed.
$sourcesJar = $output -replace '\.aar$', '-sources.jar'
if (Test-Path $sourcesJar) { Remove-Item $sourcesJar -Force }

# ---- Strip build-machine paths from the embedded Go build info -------------
# `gomobile bind` runs Go with -trimpath, but Go still records the absolute
# directory of local `replace` targets in .go.buildinfo (here: the main module
# and third_party/anet). That would leak the build machine's directory layout
# into the shipped AAR, so rewrite that prefix to an equal-length neutral
# placeholder. Build info is read-only metadata; nothing resolves it at runtime.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$staging = Join-Path ([System.IO.Path]::GetTempPath()) ('tailbridge-aar-' + [Guid]::NewGuid().ToString('N'))
$zip = [System.IO.Compression.ZipFile]::OpenRead($output)
try {
    [System.IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip, $staging)
}
finally {
    $zip.Dispose()
}
try {
    $soPath = Join-Path $staging 'jni/arm64-v8a/libgojni.so'
    if (Test-Path $soPath) {
        $latin1 = [System.Text.Encoding]::GetEncoding(28591)
        $bytes = [System.IO.File]::ReadAllBytes($soPath)
        $text = $latin1.GetString($bytes)
        $root = $repoRoot.TrimEnd('\')
        if ($text.Contains($root)) {
            $placeholder = 'C:\tailphone'
            if ($placeholder.Length -gt $root.Length) {
                $placeholder = $placeholder.Substring(0, $root.Length)
            }
            else {
                $placeholder = $placeholder.PadRight($root.Length, '_')
            }
            $text = $text.Replace($root, $placeholder)
            [System.IO.File]::WriteAllBytes($soPath, $latin1.GetBytes($text))
            Write-Host ("sanitized build-info path ({0} -> {1})" -f $root, $placeholder)
        }
    }
    $repacked = "$output.tmp"
    # Repack from the modified staging tree (not from the original archive)
    # with explicit forward-slash entry names so the result is a normal AAR.
    $stagingFull = (Resolve-Path $staging).Path
    $dst = [System.IO.Compression.ZipFile]::Open($repacked, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem $staging -Recurse -File) {
            $relative = $file.FullName.Substring($stagingFull.Length + 1).Replace('\', '/')
            $newEntry = $dst.CreateEntry($relative, [System.IO.Compression.CompressionLevel]::Optimal)
            $inStream = [System.IO.File]::OpenRead($file.FullName)
            $outStream = $newEntry.Open()
            try { $inStream.CopyTo($outStream) }
            finally { $outStream.Dispose(); $inStream.Dispose() }
        }
    }
    finally { $dst.Dispose() }
    Move-Item -Force $repacked $output
    Remove-Item $staging -Recurse -Force
}
catch {
    Remove-Item $staging -Recurse -Force -ErrorAction SilentlyContinue
    throw
}

$item = Get-Item $output
Write-Host ("built {0} ({1:N0} bytes)" -f $item.FullName, $item.Length)
