import '../l10n/l10n.dart';

/// Build-time app metadata.
///
/// Native platforms report the installed version at runtime (`dsh/update` `info`);
/// this constant is the fallback (kept in sync with `pubspec.yaml`: `version: 1.0.16+1`).
/// Release builds can also override it: `flutter build apk --dart-define=DSH_APP_VERSION=1.2.0+7`.
abstract final class AppInfo {
  static const version = String.fromEnvironment('DSH_APP_VERSION', defaultValue: '1.0.16+1');

  /// "1.0.0 (1)" for display.
  static String get displayVersion {
    final parts = version.split('+');
    return parts.length == 2 ? '${parts[0]} (${parts[1]})' : version;
  }

  /// The app's name as the phone shows it: launcher, Recents, notifications, system
  /// settings, the licence page. Matches `android:label` in AndroidManifest.xml.
  static const name = 'Xagent';

  /// The in-app wordmark: the drawer's lockup, the welcome page and the brand mark's
  /// spoken label.
  static const wordmark = 'Xagent';

  /// Required wording: the app is built on DSH but is not an official DeepSeek product.
  /// Shown on the About and licence pages.
  static String get disclaimer => appL10n.stateAppDisclaimer;

  /// The line under the brand mark (welcome page, 关于 dsh-go).
  static String get slogan => appL10n.appSlogan;

  /// The fork's maintainer, shown on the About page and the licence page.
  static const author = 'XAgent-Xcoder';
  static const authorGithubUrl = 'https://github.com/XAgent-Xcoder';

  /// This fork's repository.
  static const forkRepo = 'XAgent-Xcoder/Xagent-IOS';
  static const forkRepoUrl = 'https://github.com/$forkRepo';

  static const deepseekPlatform = 'https://platform.deepseek.com/api_keys';
  static const remoteConsole = 'https://agent.xcodex.vip/app';

  /// The Xagent project, credited under the remote card as its name, linking
  /// to the fork repository (its home).
  static const remoteProject = 'Xagent';
  static const remoteProjectUrl = forkRepoUrl;
}
