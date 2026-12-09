import 'dart:convert';

import 'update_http.dart';
import 'version.dart';

/// The iOS release endpoint served by Xagent server (`GET /ios/latest.json`).
final Uri iosLatestReleaseUri = Uri.parse('https://agent.xcodex.vip/ios/latest.json');

/// Parsed payload from `GET /ios/latest.json`.
class IosReleaseInfo {
  const IosReleaseInfo({
    required this.version,
    required this.notes,
    required this.appStoreUrl,
  });

  /// Semver + integer build number (e.g. `1.0.16+1`).
  final AppVersion version;

  /// Markdown release notes (may be empty).
  final String notes;

  /// HTTPS App Store listing URL.
  final Uri appStoreUrl;

  /// Stable identifier for "skip this version" persistence (`1.0.16+1`).
  String get skipKey => version.build == null ? version.name : '${version.name}+${version.build}';
}

/// Parses `GET /ios/latest.json`; returns null when required fields are missing
/// or malformed.
IosReleaseInfo? parseIosRelease(Object? decoded) {
  if (decoded is! Map) return null;
  final rawVersion = decoded['version'];
  final rawBuild = decoded['build'];
  final rawUrl = decoded['appStoreUrl'];
  if (rawVersion is! String || rawBuild is! num || rawUrl is! String) return null;
  final build = rawBuild.toInt();
  if (build <= 0 || rawBuild != build) return null;
  final parsedVersion = AppVersion.tryParse(rawVersion)?.withBuild(build);
  if (parsedVersion == null) return null;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
  final rawNotes = decoded['notes'];
  return IosReleaseInfo(
    version: parsedVersion,
    notes: rawNotes is String ? rawNotes.trim() : '',
    appStoreUrl: uri,
  );
}

sealed class IosCheckOutcome {
  const IosCheckOutcome();
}

final class IosCheckAvailable extends IosCheckOutcome {
  const IosCheckAvailable(this.release);
  final IosReleaseInfo release;
}

final class IosCheckUpToDate extends IosCheckOutcome {
  const IosCheckUpToDate();
}

final class IosCheckUnavailable extends IosCheckOutcome {
  const IosCheckUnavailable();
}

/// Lightweight iOS App Store update checker: fetches `latest.json` and compares
/// against [installed].
class IosUpdateChecker {
  IosUpdateChecker({required this.http, Uri? endpoint}) : endpoint = endpoint ?? iosLatestReleaseUri;

  final UpdateHttp http;
  final Uri endpoint;

  Future<IosCheckOutcome> check(AppVersion installed) async {
    try {
      final response = await http.get(
        endpoint,
        headers: {'accept': 'application/json', 'user-agent': updaterAgent},
        timeout: const Duration(seconds: 8),
      );
      if (response.status != 200) {
        await response.discard();
        return const IosCheckUnavailable();
      }
      final text = await response.text(maxBytes: 256 * 1024, timeout: const Duration(seconds: 8));
      final release = parseIosRelease(jsonDecode(text));
      if (release == null) return const IosCheckUnavailable();
      return release.version.isNewerThan(installed) ? IosCheckAvailable(release) : const IosCheckUpToDate();
    } catch (_) {
      return const IosCheckUnavailable();
    }
  }
}
