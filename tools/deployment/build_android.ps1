# Builds the Android app on Windows.
#
#   tools\deployment\build_android.ps1 -App test
#       "Night Owl Test" for a phone on a cable: an APK that installs beside
#       the real app.
#   tools\deployment\build_android.ps1 -App play -Build 101
#       the bundle (.aab) for Google Play, signed with the upload key
#       (android_upload_key.ps1). Play takes every build number once, and only
#       upwards; docs/play-store/RELEASES.md has the last one.
#
# -Defines names the JSON with the public settings of the server
# (BACKEND_URL, BACKEND_PUBLIC_KEY); it lives outside the project.
#
# The build runs in a copy of the project (-Copy), so the project can be worked
# on meanwhile and Gradle's files stay out of it. The result goes to -Out.
param(
    [Parameter(Mandatory = $true)][ValidateSet('test', 'play')][string]$App,
    [int]$Build = 0,
    [string]$Defines = (Join-Path $env:USERPROFILE 'no-apk-staging-defines.json'),
    [string]$Copy = (Join-Path $env:USERPROFILE 'no-apk'),
    [string]$Out = (Join-Path $env:USERPROFILE 'NightOwlBuilds'),
    [string]$Keys = (Join-Path $env:USERPROFILE 'NightOwlKeys')
)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$play = $App -eq 'play'

# ── What is built, and for which server ──
$commit = (& git -C $project rev-parse --short HEAD).Trim()
$changed = & git -C $project status --porcelain -- lib assets web android pubspec.yaml pubspec.lock
if ($changed) {
    if ($play) { throw "Commit these first, so the build can be found again:`n$($changed -join "`n")" }
    $commit += '-changed'
}
$settings = Get-Content -Raw $Defines | ConvertFrom-Json
$server = switch -Regex ($settings.BACKEND_URL) {
    'sreojqqqhdzkfsrbvlpl' { 'staging' }
    'jbbdnpsvstwxtgtjoeru' { 'production' }
    default { throw "Unknown server in $Defines" }
}
$version = [regex]::Match((Get-Content -Raw "$project\pubspec.yaml"), '(?m)^version:\s*([\d.]+)').Groups[1].Value
if ($play) {
    if ($Build -lt 101) { throw 'Give the build number for Google Play, 101 or higher: -Build 101' }
    foreach ($file in 'key.properties', 'upload_certificate.pem') {
        if (-not (Test-Path (Join-Path $Keys $file))) {
            throw "There is no upload key in $Keys. The owner makes it with tools\deployment\android_upload_key.ps1"
        }
    }
    $name = "night-owl-$version-$Build-$server-$commit.aab"
} else {
    $name = "night-owl-test-$server-$commit.apk"
}
"building $name"

# ── The copy ──
New-Item -ItemType Directory -Force $Copy, $Out | Out-Null
# web: the app shows some pages of the site itself (PolicyScreen).
foreach ($folder in 'lib', 'assets', 'web') {
    & robocopy "$project\$folder" "$Copy\$folder" /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Copying $folder failed ($LASTEXITCODE)" }
}
# /MIR would delete the copy's own local.properties and test key.
& robocopy "$project\android\app\src" "$Copy\android\app\src" /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
& robocopy "$project\android" "$Copy\android" /E /XD .gradle .kotlin build /XF key.properties local.properties /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "Copying android failed ($LASTEXITCODE)" }
foreach ($file in 'pubspec.yaml', 'pubspec.lock') { Copy-Item "$project\$file" $Copy -Force }

# Plugins still below the app's compileSdk would stop the build.
Add-Content -Path "$Copy\android\build.gradle.kts" -Encoding utf8 -Value @'

subprojects {
    plugins.withId("com.android.library") {
        extensions.getByType(com.android.build.api.variant.LibraryAndroidComponentsExtension::class.java)
            .finalizeDsl { ext -> if ((ext.compileSdk ?: 0) < 36) ext.compileSdk = 36 }
    }
}
'@

# ── The build ──
$arguments = @('build', $(if ($play) { 'appbundle' } else { 'apk' }), '--release',
    "--dart-define-from-file=$Defines", '--dart-define=DEVICE_PREVIEW=false',
    "--dart-define=BUILD_LABEL=$commit")
if ($play) {
    $arguments += "--build-name=$version", "--build-number=$Build",
        "--android-project-arg=signingProperties=$("$Keys\key.properties" -replace '\\', '/')"
} else {
    $arguments += '--target-platform', 'android-arm64', '--android-project-arg=nightowlTest=true'
}
$built = if ($play) { "$Copy\build\app\outputs\bundle\release\app-release.aab" }
         else { "$Copy\build\app\outputs\flutter-apk\app-release.apk" }
# Gone before the build, so what is there afterwards is of this build.
if (Test-Path $built) { Remove-Item $built -Force }
$log = Join-Path $Out 'build.log'
$started = Get-Date
Push-Location $Copy
$ErrorActionPreference = 'Continue'   # Gradle writes warnings to stderr
try {
    & flutter @arguments 2>&1 | ForEach-Object { "$_" } | Out-File -Encoding utf8 $log
    $code = $LASTEXITCODE
    # The Gradle daemon would keep 3 GB of memory.
    & "$Copy\android\gradlew.bat" -p "$Copy\android" --stop 2>&1 | Out-Null
} finally {
    Pop-Location
}
# Flutter looks into a finished bundle with the Android command-line tools and
# reports a failure when they are not installed. The check below looks for the
# same thing, so the bundle is good if it passes that.
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { "$env:LOCALAPPDATA\Android\Sdk" }
$uninspected = $play -and -not (Test-Path "$sdk\cmdline-tools") -and
    (Select-String -Path $log -SimpleMatch 'failed to strip debug symbols' -Quiet)
if ($code -ne 0 -and -not $uninspected) { Get-Content $log -Tail 40; exit $code }
if (-not (Test-Path $built)) { Get-Content $log -Tail 40; throw "The build made no $built" }

# ── The check ──
$check = @("$PSScriptRoot\android_verify.py", $built)
if ($play) { $check += '--certificate', (Join-Path $Keys 'upload_certificate.pem') }
& python @check
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$result = Join-Path $Out $name
Copy-Item $built $result -Force
"$result"
"{0:N1} MB, sha256 {1}, {2:N0} minutes" -f ((Get-Item $result).Length / 1MB),
    (Get-FileHash $result -Algorithm SHA256).Hash.ToLower(), ((Get-Date) - $started).TotalMinutes
