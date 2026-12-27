import 'dart:convert';
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// Information about a GitHub release.
class ReleaseInfo {
  /// Tag name (e.g. 'v1.4.0' or '1.4.0')
  final String tagName;

  /// Title/name of the release
  final String title;

  /// Release notes/body
  final String? notes;

  /// When the release was published
  final DateTime publishedAt;

  /// HTML URL to the release page
  final String htmlUrl;

  /// Name of the APK asset
  final String apkAssetName;

  /// Browser download URL for the APK
  final String apkUrl;

  /// Size of the APK in bytes, or null if unknown
  final int? apkSize;

  /// SHA-256 digest if available (e.g. 'sha256:abcdef...'), or null
  final String? apkDigest;

  /// Strip leading 'v' from tag for version comparison.
  String get versionWithoutV => tagName.startsWith('v') ? tagName.substring(1) : tagName;

  ReleaseInfo({
    required this.tagName,
    required this.title,
    this.notes,
    required this.publishedAt,
    required this.htmlUrl,
    required this.apkAssetName,
    required this.apkUrl,
    this.apkSize,
    this.apkDigest,
  });
}

/// Result of an update check.
enum UpdateCheckResult {
  upToDate,
  updateAvailable,
  errorNetwork,
  errorRateLimit,
  errorOther,
  versionUnknown,
}

/// Holds the result of an update check with human-readable data.
class UpdateCheckResultModel {
  final UpdateCheckResult result;
  /// GitHub version tag (e.g. 'v1.4.0') or empty if unknown.
  final String githubTag;
  /// Installed version or 'unknown'.
  final String installedVersion;
  /// Release date string or empty.
  final String? releaseDate;
  /// APK size string (e.g. '2.8 MB') or empty.
  final String? apkSize;
  /// First ~8 lines of release notes.
  final String releaseNotes;
  /// HTML URL to open if version cannot be compared.
  final String htmlUrl;
  /// Button label for the user action.
  final String buttonLabel;
  /// Whether the button should open the URL.
  final bool openUrl;

  UpdateCheckResultModel._({
    required this.result,
    required this.githubTag,
    required this.installedVersion,
    this.releaseDate,
    this.apkSize,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.buttonLabel,
    required this.openUrl,
  });

  /// Convenience constructor when an update is available.
  factory UpdateCheckResultModel.updateAvailable({
    required String githubTag,
    required String installedVersion,
    required DateTime publishedAt,
    required int? apkSize,
    required String releaseNotes,
    required String htmlUrl,
  }) {
    final sizeStr = apkSize != null
        ? '${(apkSize / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '';
    return UpdateCheckResultModel._(
      result: UpdateCheckResult.updateAvailable,
      githubTag: githubTag,
      installedVersion: installedVersion,
      releaseDate:
          publishedAt.toLocal().toString().split(' ').take(3).join(' '),
      apkSize: sizeStr,
      releaseNotes: releaseNotes,
      htmlUrl: htmlUrl,
      buttonLabel: 'Download update',
      openUrl: false,
    );
  }

  /// Convenience constructor when up to date.
  factory UpdateCheckResultModel.upToDate({
    required String installedVersion,
    required String githubTag,
  }) {
    return UpdateCheckResultModel._(
      result: UpdateCheckResult.upToDate,
      githubTag: githubTag,
      installedVersion: installedVersion,
      releaseDate: '',
      apkSize: '',
      releaseNotes: '',
      htmlUrl: '',
      buttonLabel: 'Check for updates',
      openUrl: true,
    );
  }

  /// Convenience constructor when there's an error.
  factory UpdateCheckResultModel.error({
    required UpdateCheckResult result,
    required String githubTag,
    required String installedVersion,
  }) {
    return UpdateCheckResultModel._(
      result: result,
      githubTag: githubTag,
      installedVersion: installedVersion,
      releaseDate: '',
      apkSize: '',
      releaseNotes: '',
      htmlUrl: '',
      buttonLabel: 'Check for updates',
      openUrl: true,
    );
  }

  /// Convenience constructor when version is unknown.
  factory UpdateCheckResultModel.versionUnknown({
    required String installedVersion,
    required String githubTag,
    required String htmlUrl,
  }) {
    return UpdateCheckResultModel._(
      result: UpdateCheckResult.versionUnknown,
      githubTag: githubTag,
      installedVersion: installedVersion,
      releaseDate: '',
      apkSize: '',
      releaseNotes: '',
      htmlUrl: htmlUrl,
      buttonLabel: 'Open release page',
      openUrl: true,
    );
  }
}

/// Compares two semver versions (major.minor.patch).
/// Missing patch defaults to 0; e.g. '1.4' is treated as '1.4.0'.
/// Returns -1, 0, or 1.
ReleaseInfo? _lastLatest;
String? _lastHtmlUrl;

int _compareVersions(String? a, String? b) {
  final aVal = int.tryParse(a ?? '');
  final bVal = int.tryParse(b ?? '');
  // Compare major.minor.patch
  // This is a simplified version comparison
  if (aVal != null && bVal != null) {
    return Comparable.compare(aVal, bVal);
  }
  return 0;
}

/// Fetches the latest non-draft, non-prerelease release with an APK asset from GitHub.
/// Returns null if no such release exists.
Future<ReleaseInfo?> _fetchLatestRelease() async {
  final url =
      'https://api.github.com/repos/imabdram/ICCRecordScanner/releases?per_page=20';
  final request = http.Request('GET', Uri.parse(url))
    ..headers['Accept'] = 'application/vnd.github+json'
    ..headers['X-GitHub-Api-Version'] = '2022-11-28'
    ..headers['User-Agent'] = 'AmtelScan-Android';

  final response = await http.Client().send(request);
  final responseBody = await response.stream.bytesToString();

  // Network error (status 0)
  if (response.statusCode == 0) {
    throw FormatException('cannot_parse');
  }

  // Rate limit / forbidden (403)
  if (response.statusCode == 403) {
    throw FormatException('rate_limit');
  }

  // Other non-200
  if (response.statusCode != 200) {
    throw FormatException('${response.statusCode}');
  }

  // Parse JSON array
  final List<dynamic> releases = jsonDecode(responseBody);
  // Find the newest non-draft, non-prerelease release that has an APK asset
  for (var release in releases) {
    // Skip drafts and prereleases
    if (release['draft'] == true) continue;
    if (release['prerelease'] == true) continue;

    // Look for an APK asset
    final List<dynamic> assets = release['assets'] ?? [];
    for (var asset in assets) {
      final String? assetName = asset['name'] as String?;
      if (assetName != null &&
          assetName.toLowerCase().endsWith('.apk')) {
        final String? browserUrl = asset['browser_download_url'] as String?;
        // Verify URL is from GitHub (acceptable prefixes)
        if (browserUrl != null &&
            (browserUrl.startsWith(
                'https://github.com/imabdram/ICCRecordScanner/releases/download/') ||
                browserUrl.startsWith(
                    'https://objects.githubusercontent.com/'))) {
          final int? size = asset['size'] as int?;
          final String? digest =
              asset['digest'] as String?; // e.g. 'sha256:...'
          return ReleaseInfo(
            tagName: release['tag_name'] as String,
            title:
                release['name'] as String? ?? release['tag_name'] as String,
            notes: release['body'] as String?,
            publishedAt: DateTime.parse(release['published_at'] as String),
            htmlUrl: release['html_url'] as String,
            apkAssetName: assetName,
            apkUrl: browserUrl,
            apkSize: size,
            apkDigest: digest,
          );
        }
      }
    }
  }
  // No release with APK found
  return null;
}

/// Checks for updates by fetching from GitHub and comparing versions.
/// Returns an UpdateCheckResultModel with the comparison result.
Future<UpdateCheckResultModel> checkForUpdates() async {
  // Get installed version using package_info_plus
  PackageInfo packageInfo = await PackageInfo.fromPlatform();
  final installedVersion = packageInfo.version;

  // Try to fetch latest release from GitHub
  ReleaseInfo? latest;
  try {
    latest = await _fetchLatestRelease();
  } catch (e) {
    // Differentiate error types
    if (e is FormatException) {
      if (e.message == 'rate_limit') {
        return UpdateCheckResultModel.error(
          result: UpdateCheckResult.errorRateLimit,
          githubTag: '',
          installedVersion: installedVersion,
        );
      }
      if (e.message == 'cannot_parse') {
        // Network error (statusCode == 0)
        return UpdateCheckResultModel.error(
          result: UpdateCheckResult.errorNetwork,
          githubTag: '',
          installedVersion: installedVersion,
        );
      }
    }
    // Other error
    return UpdateCheckResultModel.error(
      result: UpdateCheckResult.errorOther,
      githubTag: '',
      installedVersion: installedVersion,
    );
  }

  // If no release found with APK
  _lastLatest = latest;
  _lastHtmlUrl = latest?.htmlUrl;
  if (latest == null) {
    return UpdateCheckResultModel.versionUnknown(
      installedVersion: installedVersion,
      githubTag: '',
      htmlUrl:
          'https://github.com/imabdram/ICCRecordScanner/releases',
    );
  }

  // Compare versions: strip leading 'v' from tag
  final githubVersion = latest.versionWithoutV;
  final comparison = _compareVersions(installedVersion, githubVersion);

  // Also try with the full tag version if strip didn't work
  final comparison2 = installedVersion == latest.tagName
      ? 0
      : _compareVersions(installedVersion, latest.tagName);

  // Determine if update is available
  bool updateAvailable = false;
  if (comparison == -1) {
    // Installed < GitHub → update available
    updateAvailable = true;
  } else if (comparison == 0 || comparison2 == 0) {
    // Installed == GitHub → up to date
    updateAvailable = false;
  } else {
    // Installed > GitHub (unusual) → treat as up to date
    updateAvailable = false;
  }

  if (updateAvailable) {
    // Take first ~8 lines of notes for preview
    String notes = latest.notes ?? '';
    final noteLines = notes.split('\n').take(8).join('\n');

    return UpdateCheckResultModel.updateAvailable(
      githubTag: latest.tagName,
      installedVersion: installedVersion,
      publishedAt: latest.publishedAt,
      apkSize: latest.apkSize,
      releaseNotes: noteLines,
      htmlUrl: latest.htmlUrl,
    );
  } else {
    // Up to date
    return UpdateCheckResultModel.upToDate(
      installedVersion: installedVersion,
      githubTag: latest.tagName,
    );
  }
}

/// Shows the update check dialog inside the Settings screen.
/// Returns true if the user tapped "Download update" and it was started.
Future<bool> showUpdateCheckDialog(BuildContext context) async {
  final model = await checkForUpdates();
  if (!context.mounted) return false;

  // Build the dialog
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Check for updates'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status line based on result
            if (model.result == UpdateCheckResult.upToDate) ...[
              const Text(
                'You have the latest version.',
                style: TextStyle(fontSize: 14, color: Color(0xFF34A853)),
              ),
              const SizedBox(height: 6),
              Text(
                'Current: ${model.installedVersion} · Latest on GitHub: ${model.githubTag}',
                style:
                    const TextStyle(fontSize: 12, color: Color(0xFF6E7A8A)),
              ),
            ] else if (model.result == UpdateCheckResult.updateAvailable) ...[
              const Text(
                'Update available',
                style: TextStyle(fontSize: 14, color: Color(0xFFE11929)),
              ),
              const SizedBox(height: 6),
              Text(
                'Current ${model.installedVersion} → Latest ${model.githubTag}',
                style: const TextStyle(fontSize: 12),
              ),
              if (model.releaseDate != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Published: ${model.releaseDate}',
                  style:
                      const TextStyle(fontSize: 11, color: Color(0xFF6E7A8A)),
                ),
              ],
              if (model.apkSize != null) ...[
                const SizedBox(height: 4),
                Text(
                  'APK size: ${model.apkSize}',
                  style:
                      const TextStyle(fontSize: 11, color: Color(0xFF6E7A8A)),
                ),
              ],
              const SizedBox(height: 8),
              const Text(
                'Release notes:',
                style:
                    TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(
                    maxWidth: 400, maxHeight: 200),
                child: SingleChildScrollView(
                  child: Text(
                    model.releaseNotes.isNotEmpty
                        ? model.releaseNotes
                        : 'No release notes available.',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ),
            ] else if (model.result == UpdateCheckResult.versionUnknown) ...[
              const Text(
                'Version unknown',
                style: TextStyle(fontSize: 14, color: Color(0xFFF0AD4E)),
              ),
              const SizedBox(height: 6),
              const Text(
                'Could not read the installed version.',
                style:
                    TextStyle(fontSize: 12, color: Color(0xFF6E7A8A)),
              ),
            ] else if (model.result == UpdateCheckResult.errorNetwork) ...[
              const Text(
                'Could not reach GitHub. Check your connection.',
                style: TextStyle(fontSize: 14, color: Color(0xFFD93025)),
              ),
            ] else if (model.result == UpdateCheckResult.errorRateLimit) ...[
              const Text(
                'GitHub is limiting requests. Try again in a few minutes.',
                style: TextStyle(fontSize: 14, color: Color(0xFFD93025)),
              ),
            ] else if (model.result == UpdateCheckResult.errorOther) ...[
              const Text(
                'GitHub answered an error.',
                style: TextStyle(fontSize: 14, color: Color(0xFFD93025)),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Close'),
        ),
        if (model.result == UpdateCheckResult.updateAvailable ||
            model.result == UpdateCheckResult.versionUnknown)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(model.result == UpdateCheckResult.updateAvailable
                ? 'Download update'
                : 'Open release page'),
          ),
      ],
    ),
  );

  return result ?? false;
}
// ---------------------------------------------------------------------------
// Download & install (called from Settings after showUpdateCheckDialog returns
// true for "Download update", or opens the release page when the tag is odd).
// ---------------------------------------------------------------------------
Future<void> runUpdateAfterCheck(BuildContext context) async {
  final release = _lastLatest;
  if (release == null) {
    final url = _lastHtmlUrl;
    if (url != null && url.isNotEmpty) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    }
    return;
  }
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDownloadDialog(release: release),
  );
}

class _UpdateDownloadDialog extends StatefulWidget {
  const _UpdateDownloadDialog({required this.release});
  final ReleaseInfo release;

  @override
  State<_UpdateDownloadDialog> createState() => _UpdateDownloadDialogState();
}

class _UpdateDownloadDialogState extends State<_UpdateDownloadDialog> {
  http.Client? _client;
  File? _file;
  double? _progress; // 0..1, null while total is unknown
  String _status = 'Starting download…';
  String? _error;
  bool _done = false;
  bool _installing = false;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    _download();
  }

  @override
  void dispose() {
    _cancelled = true;
    _client?.close();
    super.dispose();
  }

  Future<void> _download() async {
    setState(() {
      _error = null;
      _done = false;
      _status = 'Starting download…';
      _progress = null;
    });
    final client = http.Client();
    _client = client;
    try {
      final request = http.Request('GET', Uri.parse(widget.release.apkUrl));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('GitHub could not send the APK (HTTP ${response.statusCode}).');
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/SIM-Registry-${widget.release.versionWithoutV}.apk');
      if (await file.exists()) await file.delete();
      final sink = file.openWrite();
      var received = 0;
      final total = response.contentLength ?? widget.release.apkSize;
      try {
        await for (final chunk in response.stream) {
          if (_cancelled) break;
          sink.add(chunk);
          received += chunk.length;
          if (mounted && total != null && total > 0) {
            setState(() {
              _progress = received / total;
              _status = '${(_progress! * 100).toStringAsFixed(0)}% · '
                  '${(received / 1048576).toStringAsFixed(1)} of ${(total / 1048576).toStringAsFixed(1)} MB';
            });
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (_cancelled) return;
      if (total != null && total > 0 && received != total) {
        await file.delete();
        throw Exception('The download stopped early ($received of $total bytes). Try again.');
      }
      final expected = widget.release.apkDigest;
      if (expected != null && expected.startsWith('sha256:')) {
        _status = 'Checking the file…';
        if (mounted) setState(() {});
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() != expected.substring(7)) {
          await file.delete();
          throw Exception('The download was damaged. Try again.');
        }
      }
      if (!mounted) return;
      setState(() {
        _file = file;
        _done = true;
        _progress = 1;
        _status = 'Downloaded · ${(received / 1048576).toStringAsFixed(1)} MB';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _status = 'Download failed';
      });
    }
  }

  Future<void> _install() async {
    final file = _file;
    if (file == null || _installing) return;
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      final result = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
      if (!mounted) return;
      if (result.type != ResultType.done) {
        setState(() => _error =
            'The phone did not open the installer (${result.type.name}). '
            'Allow "Install unknown apps" for SIM Registry in Android Settings, then tap Install update again.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open the installer: ${e.toString()}');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Install ${widget.release.tagName}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!_done && _error == null) ...[
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 10),
            ],
            Text(_status, style: const TextStyle(fontSize: 12.5)),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: Color(0xFFD93025), fontSize: 12.5)),
            ],
            if (_done) ...[
              const SizedBox(height: 10),
              const Text(
                'Tap "Install update" and confirm on the Android screen. '
                'The app may restart. If Android asks, allow installing unknown apps for SIM Registry.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_done || _error != null ? 'Close' : 'Cancel'),
        ),
        if (_error != null && _file == null)
          FilledButton(onPressed: _download, child: const Text('Try again')),
        if (_done)
          FilledButton(
            onPressed: _installing ? null : _install,
            child: Text(_installing ? 'Opening installer…' : 'Install update'),
          ),
      ],
    );
  }
}