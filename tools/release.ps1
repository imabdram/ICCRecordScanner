<#
.SYNOPSIS
  Release the Android app: bump the version, test, build the APK, push, publish a GitHub Release.

.DESCRIPTION
  One command for a release. From the repo root:

      .\tools\release.cmd                  # patch bump: 2.3.0+6 -> 2.3.1+7, build, publish
      .\tools\release.cmd -Minor           # minor bump: 2.3.0 -> 2.4.0
      .\tools\release.cmd -Major           # major bump
      .\tools\release.cmd -Version 2.5.0   # exact version
      .\tools\release.cmd -Notes "..."     # release notes (default: commits since last tag)
      .\tools\release.cmd -Plan            # only show what would happen, change nothing
      .\tools\release.cmd -SkipChecks      # skip flutter analyze/test (not recommended)
      .\tools\release.cmd -Arm64Only       # small arm64-only APK (not universal)

  By default the APK is UNIVERSAL (all CPU types, ~75 MB) so it installs on both
  32-bit and 64-bit Android phones. Use -Arm64Only only when every phone on the
  rollout is known to be 64-bit and you want a smaller download.

  What it does, in order:
    1. checks you are on main; every pending change is included in the release commit;
    2. computes the next version and the next build number;
    3. writes `version: X.Y.Z+N` in pubspec.yaml (the app reads it from the APK, so the
       app's "current version" is the same value — no second copy to forget);
    4. flutter analyze --no-pub and flutter test --no-pub;
    5. flutter build apk --release (all CPU types; -Arm64Only for arm64-v8a only) -> copies the APK to releases\Amtel-scan-X.Y.Z.apk;
    6. commits ALL pending changes + the version bump as "Release vX.Y.Z (build N)", tags vX.Y.Z;
    7. pushes main and the tag to origin;
    8. creates the GitHub Release vX.Y.Z (non-draft, non-prerelease) and uploads the APK asset.

  The in-app update checker looks at the newest non-draft, non-prerelease GitHub Release
  whose tag is a version (vX.Y.Z) and downloads its .apk asset. So publishing with this
  script is all a phone needs to see "update available".

  Token: uses $env:GH_TOKEN / $env:GITHUB_TOKEN, else `gh auth token` if you ran
  `gh auth login`, else the GitHub credential Windows Git already stores. It is never
  printed or written to disk.

  Signing: the APK is signed with android/key.properties + the keystore it points to.
  A phone only installs an update signed with the SAME key as the installed app. Keep
  android/app/icc-release.jks and key.properties safe and backed up (never commit them).
#>
[CmdletBinding()]
param(
  [switch]$Major,
  [switch]$Minor,
  [switch]$Patch,
  [string]$Version,
  [string]$Notes,
  [switch]$Plan,
  [switch]$SkipChecks,
  [switch]$Draft,
  [switch]$Prerelease,
  [switch]$Arm64Only,
  [switch]$AllAbis
)

try { Add-Type -AssemblyName System.Net.Http } catch { }
$ErrorActionPreference = 'Stop'
$repo = 'imabdram/ICCRecordScanner'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
# Universal APK is the default: an arm64-only build fails with 'App not installed'
# on 32-bit Android phones. -AllAbis is accepted as a legacy no-op.
$universal = -not $Arm64Only

function Fail([string]$message) {
  Write-Host ""
  Write-Host "ERROR: $message" -ForegroundColor Red
  exit 1
}
function Step([string]$message) { Write-Host "`n== $message" -ForegroundColor Cyan }

# ------------------------------------------------------------------ sanity ---
if (-not (Test-Path (Join-Path $root 'pubspec.yaml'))) { Fail "Run this from the ICCRecordScanner repo (pubspec.yaml not found in $root)." }
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) { Fail "flutter is not on PATH." }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Fail "git is not on PATH." }

$pubspecPath = Join-Path $root 'pubspec.yaml'
$pubspecText = [System.IO.File]::ReadAllText($pubspecPath)
$m = [regex]::Match($pubspecText, '(?m)^version:\s*([0-9]+)\.([0-9]+)\.([0-9]+)\+([0-9]+)\s*$')
if (-not $m.Success) { Fail "pubspec.yaml has no 'version: X.Y.Z+N' line." }
$curMajor = [int]$m.Groups[1].Value
$curMinor = [int]$m.Groups[2].Value
$curPatch = [int]$m.Groups[3].Value
$curBuild = [int]$m.Groups[4].Value
$curVersion = "$curMajor.$curMinor.$curPatch"

$bumpCount = @($Major, $Minor, $Patch | Where-Object { $_ }).Count
if ($Version -and $bumpCount -gt 0) { Fail "Use either -Version or -Major/-Minor/-Patch, not both." }
if ($bumpCount -gt 1) { Fail "Use only one of -Major, -Minor, -Patch." }

if ($Version) {
  if ($Version -notmatch '^([0-9]+)\.([0-9]+)\.([0-9]+)$') { Fail "Version must look like 2.4.0 (no leading v, no build number)." }
  $newVersion = $Version
} else {
  $nMajor = $curMajor; $nMinor = $curMinor; $nPatch = $curPatch
  if ($Major) { $nMajor++; $nMinor = 0; $nPatch = 0 }
  elseif ($Minor) { $nMinor++; $nPatch = 0 }
  else { $nPatch++ }
  $newVersion = "$nMajor.$nMinor.$nPatch"
}
$newBuild = $curBuild + 1
$tag = "v$newVersion"
$apkName = "Amtel-scan-$newVersion.apk"
$apkOutDir = Join-Path $root 'releases'
$apkOut = Join-Path $apkOutDir $apkName
$builtApk = Join-Path $root 'build\app\outputs\flutter-apk\app-release.apk'

$dirty = @(git status --porcelain)
if (-not $Plan) {
  $branch = (git rev-parse --abbrev-ref HEAD).Trim()
  if ($branch -ne 'main') { Fail "You are on '$branch'. Release from main." }
  if ($dirty.Count -gt 0) {
    Write-Host "  pending changes: $($dirty.Count) - they will be committed with this release:" -ForegroundColor Yellow
    git status --short | ForEach-Object { Write-Host "    $_" }
  }
}
if (git tag --list $tag) { Fail "Tag $tag already exists locally. Choose another version." }
$remoteTag = (git ls-remote --tags origin "refs/tags/$tag" 2>$null)
if ($remoteTag) { Fail "Tag $tag already exists on origin. Choose another version." }

Step "Release plan"
Write-Host "  version   $curVersion+$curBuild -> $newVersion+$newBuild"
Write-Host "  tag       $tag"
Write-Host "  APK       releases\$apkName"
Write-Host "  repo      $repo
  ABI       $(if ($universal) { "all (universal APK, installs on 32/64-bit phones)" } else { "arm64-v8a only" })"
Write-Host "  checks    $(if ($SkipChecks) { 'skipped' } else { 'flutter analyze + flutter test' })"
if ($Plan) {
  if ($dirty.Count -gt 0) {
    Write-Host ""
    Write-Host "Note: pending changes would be included in the release commit:" -ForegroundColor Yellow
    git status --short | ForEach-Object { Write-Host "  $_" }
  }
  Write-Host ""
  Write-Host "Plan only: nothing changed." -ForegroundColor Green
  exit 0
}

# ------------------------------------------------------------------ version --
if ($newVersion -eq $curVersion) { Fail "New version equals the current one ($curVersion). Bump it." }
Step "Writing version $newVersion+$newBuild to pubspec.yaml"
$newPubspec = $pubspecText -replace '(?m)^version:\s*[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+\s*$', "version: $newVersion+$newBuild"
[System.IO.File]::WriteAllText($pubspecPath, $newPubspec, (New-Object System.Text.UTF8Encoding($false)))

# ------------------------------------------------------------------ checks ---
if (-not $SkipChecks) {
  Step "flutter analyze --no-pub"
  & flutter analyze --no-pub
  if ($LASTEXITCODE -ne 0) { [System.IO.File]::WriteAllText($pubspecPath, $pubspecText, (New-Object System.Text.UTF8Encoding($false))); Fail "flutter analyze failed; pubspec.yaml version restored." }
  Step "flutter test --no-pub"
  & flutter test --no-pub
  if ($LASTEXITCODE -ne 0) { [System.IO.File]::WriteAllText($pubspecPath, $pubspecText, (New-Object System.Text.UTF8Encoding($false))); Fail "flutter test failed; pubspec.yaml version restored." }
}

# ------------------------------------------------------------------ build ----
if ($universal) {
  Step "flutter build apk --release (universal: all CPU types)"
  & flutter build apk --release
} else {
  Step "flutter build apk --release (arm64-v8a only)"
  & flutter build apk --release --target-platform android-arm64
}
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $builtApk)) { [System.IO.File]::WriteAllText($pubspecPath, $pubspecText, (New-Object System.Text.UTF8Encoding($false))); Fail "The release APK was not built; pubspec.yaml version restored." }
New-Item -ItemType Directory -Force -Path $apkOutDir | Out-Null
Copy-Item $builtApk $apkOut -Force
$apkSize = (Get-Item $apkOut).Length
Write-Host "  $apkName  $([math]::Round($apkSize / 1MB, 1)) MB"
# keep the APK out of git; it is attached to the GitHub Release instead
$ignorePath = Join-Path $root '.gitignore'
$ignoreText = if (Test-Path $ignorePath) { [System.IO.File]::ReadAllText($ignorePath) } else { '' }
if ($ignoreText -notmatch '(?m)^releases/?\s*$') {
  [System.IO.File]::AppendAllText($ignorePath, "`n# Release APKs are uploaded to GitHub Releases`nreleases/`n", (New-Object System.Text.UTF8Encoding($false)))
}

# ------------------------------------------------------------------ commit ---
Step "Commit all pending changes + version bump, and tag $tag"
git add -A
git commit -q -m "Release $tag (build $newBuild)"
if ($LASTEXITCODE -ne 0) { Fail "git commit failed." }

if (-not $Notes) {
  # git describe fails when the repo has no tags yet; list tags reachable from the previous commit instead.
  $prevTag = @(git tag --list --sort=-creatordate "HEAD~1" 2>$null | Where-Object { $_ })[0]
  if ($prevTag) {
    $Notes = (git log --pretty=format:"- %s" "$prevTag..HEAD") -join "`n"
  } else {
    $Notes = (git log -20 --pretty=format:"- %s") -join "`n"
  }
  if (-not $Notes) { $Notes = "Release $tag" }
}
git tag -a $tag -m $Notes
if ($LASTEXITCODE -ne 0) { Fail "git tag failed." }

Step "Push main and $tag to origin"
git push origin main
if ($LASTEXITCODE -ne 0) { Fail "Push failed. The commit and tag exist locally; fix access and push again: git push origin main; git push origin $tag" }
git push origin $tag
if ($LASTEXITCODE -ne 0) { Fail "Pushing the tag failed. Run: git push origin $tag" }

# ------------------------------------------------------------------ github ---
function Get-GitHubToken {
  if ($env:GH_TOKEN) { return $env:GH_TOKEN.Trim() }
  if ($env:GITHUB_TOKEN) { return $env:GITHUB_TOKEN.Trim() }
  $gh = Get-Command gh -ErrorAction SilentlyContinue
  if ($gh) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
      $t = (& gh auth token 2>$null | Select-Object -First 1)
      if ($LASTEXITCODE -eq 0 -and $t) { return ([string]$t).Trim() }
    } catch { } finally { $ErrorActionPreference = $prev }
  }
  # fall back to the GitHub credential Windows Git already stores (used by git push)
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try {
    $out = "protocol=https`nhost=github.com`n`n" | git -c credential.interactive=never credential fill 2>$null
    foreach ($line in $out) {
      if ($line -match '^password=(.+)$') { return $Matches[1].Trim() }
    }
  } catch { } finally { $ErrorActionPreference = $prev }
  Fail "No GitHub token found. Run 'gh auth login' once, or set `$env:GH_TOKEN to a classic token with 'repo' scope."
}

$token = Get-GitHubToken
$apiHeaders = @{
  Authorization          = "Bearer $token"
  Accept                 = 'application/vnd.github+json'
  'X-GitHub-Api-Version' = '2022-11-28'
  'User-Agent'           = 'AmtelScan-Releaser'
}
$apiBase = "https://api.github.com/repos/$repo"

function Invoke-GitHub([string]$method, [string]$uri, $bodyObj = $null) {
  $params = @{ Method = $method; Uri = $uri; Headers = $apiHeaders; ErrorAction = 'Stop' }
  if ($null -ne $bodyObj) {
    $params.Body = ($bodyObj | ConvertTo-Json -Depth 5)
    $params.ContentType = 'application/json'
  }
  try { return Invoke-RestMethod @params }
  catch {
    $detail = ''
    try { $detail = $_.ErrorDetails.Message } catch { }
    if ($_.Exception.Response) {
      try {
        $reader = [System.IO.StreamReader]::new($_.Exception.Response.GetResponseStream())
        $detail = $reader.ReadToEnd(); $reader.Close()
      } catch { }
    }
    Fail "GitHub $method $uri failed: $($_.Exception.Message) $detail"
  }
}

Step "Create GitHub Release $tag"
$release = $null
try {
  $release = Invoke-RestMethod -Method Get -Uri "$apiBase/releases/tags/$tag" -Headers $apiHeaders -ErrorAction Stop
} catch { $release = $null }
if ($release -and $release.id) {
  Write-Host "  Release $tag already exists (id $($release.id)); adding the APK to it."
} else {
  $bodyObj = @{
    tag_name   = $tag
    name       = $tag
    body       = $Notes
    draft      = [bool]$Draft
    prerelease = [bool]$Prerelease
  }
  $release = Invoke-GitHub 'POST' "$apiBase/releases" $bodyObj
  Write-Host "  Created release id $($release.id)"
}

$existing = @($release.assets | Where-Object { $_.name -eq $apkName })
if ($existing.Count -gt 0) {
  Fail "Release $tag already has an asset named $apkName. Delete that asset on GitHub and run: gh release upload $tag `"$apkOut`" --clobber  (or bump to a new version)."
}

Step "Upload $apkName ($([math]::Round($apkSize / 1MB, 1)) MB)"
$uploadUrl = "https://uploads.github.com/repos/$repo/releases/$($release.id)/assets?name=$([uri]::EscapeDataString($apkName))"
$client = [System.Net.Http.HttpClient]::new()
$client.Timeout = [TimeSpan]::FromMinutes(30)
$client.DefaultRequestHeaders.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
$client.DefaultRequestHeaders.Accept.ParseAdd('application/vnd.github+json')
$client.DefaultRequestHeaders.UserAgent.ParseAdd('AmtelScan-Releaser')
$fs = [System.IO.File]::OpenRead($apkOut)
try {
  $content = [System.Net.Http.StreamContent]::new($fs)
  $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::new('application/vnd.android.package-archive')
  $resp = $client.PostAsync($uploadUrl, $content).GetAwaiter().GetResult()
  $respText = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
  if (-not $resp.IsSuccessStatusCode) { Fail "Asset upload failed: HTTP $([int]$resp.StatusCode) $respText" }
  $asset = $respText | ConvertFrom-Json
  Write-Host "  Uploaded: $($asset.browser_download_url)" -ForegroundColor Green
} finally {
  $fs.Dispose(); $client.Dispose()
}

Write-Host ""
Write-Host "Released $tag (build $newBuild)" -ForegroundColor Green
Write-Host "  release: $($release.html_url)"
Write-Host "  APK:     $apkOut"
Write-Host "  phones:  Settings -> App update -> Check for updates will now offer $newVersion."
Write-Host "  undo:    delete the GitHub release, then: git push origin :refs/tags/$tag ; git tag -d $tag"
