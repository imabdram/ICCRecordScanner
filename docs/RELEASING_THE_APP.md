# Releasing the Android app (one command)

The release script bumps the app version, tests, builds the signed APK, pushes the
commit and tag to GitHub, creates the GitHub Release and uploads the APK asset. The
in-app "Check for updates" reads GitHub Releases, so after this command phones see the
new version.

## Command

From the repo root (`C:\Users\HCF\Desktop\icc_id_scanner\ICCRecordScanner`):

```powershell
.\tools\release.cmd                 # patch bump: 2.3.0+6 -> 2.3.1+7
.\tools\release.cmd -Minor          # 2.3.0 -> 2.4.0
.\tools\release.cmd -Major          # 2.3.0 -> 3.0.0
.\tools\release.cmd -Version 2.5.0  # exact version
.\tools\release.cmd -Notes "What changed in this release"
.\tools\release.cmd -Plan           # shows version, tag, APK name; changes nothing
.\tools\release.cmd -SkipChecks     # skip flutter analyze/test (not recommended)
.\tools\release.cmd -Arm64Only      # small arm64-only APK (skip on mixed/older phones)
```

`release.cmd` only runs `release.ps1` with `-ExecutionPolicy Bypass` for this one script.

## What it does

1. Checks you are on `main`. Uncommitted and untracked changes are not refused: they are included in the release commit (`git add -A`). `releases/` and secrets stay ignored.
2. Reads `version: X.Y.Z+N` from `pubspec.yaml`, computes the next version and build
   number `N+1`.
3. Writes the new `version:` line in `pubspec.yaml`. This is the **only** place the
   version lives: Android's `versionName`/`versionCode` come from it, the APK carries
   it and the app's update screen reads the installed version from the APK
   (`package_info_plus`). Nothing else needs editing.
4. Runs `flutter analyze --no-pub` then `flutter test --no-pub`. A failure restores only the version line in
   `pubspec.yaml` (other edits are kept) and stops; the pending changes are left uncommitted for you to fix.
5. Runs `flutter build apk --release` for **all CPU types** by default (signed with `android/key.properties` + the
   keystore it points to) and copies the result to `releases\Amtel-scan-X.Y.Z.apk`
   (`releases/` is git-ignored). A single APK asset is uploaded, so the in-app updater
   works unchanged. The universal APK is ~71 MB. `-Arm64Only` builds a ~36 MB APK for
   arm64-v8a only — use it only when every phone in use is 64-bit; 32-bit phones show
   'App not installed' with that APK. (v2.3.3–2.3.8 were arm64-only, which is why a
   32-bit phone said 'App not installed'.)
6. Commits **all** pending changes plus the version bump with `Release vX.Y.Z (build N)`, creates tag `vX.Y.Z`.
   Notes default to the commits since the previous tag.
7. Pushes `main` and the tag to `origin`.
8. Creates GitHub Release `vX.Y.Z` (non-draft, non-prerelease) with that note and
   uploads the APK asset via the GitHub API.

## Token

The script takes the token from, in order:

1. `$env:GH_TOKEN` or `$env:GITHUB_TOKEN`,
2. `gh auth token` (if you ran `gh auth login` once),
3. the GitHub credential Windows Git already stores for `github.com` (the same one
   `git push` uses).

Nothing is written to disk and the token is never printed. If all three fail, run
`gh auth login` once.

## How the app finds the update

The update checker asks GitHub for `imabdram/ICCRecordScanner` releases and takes the
newest **non-draft, non-prerelease** release that has an `.apk` asset; its tag
(`vX.Y.Z`) is compared with the installed version. Publish with this script and it
works. A draft or pre-release is invisible to the update checker (use those only for
manual testers). Bump the version before building, otherwise phones keep offering the
same update.

An installed app only accepts an update APK signed with the **same key** as the one
already on the phone. Never change or lose `android/app/icc-release.jks` and
`android/key.properties` (both must stay out of git and be backed up separately).

## If something fails

- **Pending changes** — they are committed with the release by design. `-Plan` lists what would be included without changing anything. `releases/`, `*.apk`, `*.jks`, `key.properties` stay ignored by `.gitignore`.
- **Tag already exists** — choose another version; a tag is never reused.
- **Release already has an asset named the APK** — delete that asset on GitHub and
  upload the new file, or bump to a new version. The script does reuse an existing
  release that has no such asset.
- **Push failed** — the commit and tag exist locally; fix access then run
  `git push origin main` and `git push origin vX.Y.Z`; then create the release on GitHub
  and upload the APK from `releases\`.
- **Asset upload failed after the release was created** — re-run the same version:
  the script finds the empty release and uploads the APK into it.

## Undo a published release

Delete the release on GitHub (Releases → the tag → Delete), then:

```powershell
git push origin :refs/tags/vX.Y.Z
git tag -d vX.Y.Z
```

Phones keep the installed version until a newer release is published; the update
screen simply stops offering the deleted version.
