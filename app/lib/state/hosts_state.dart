import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../remote/link_status.dart';
import '../remote/relay/dsh_remote_backend.dart';
import '../remote/relay/watch_pair_channel.dart';
import 'app_info.dart';
import '../remote/relay/relay_backend.dart';
import '../remote/relay/webrtc_peer.dart';
import '../remote/secret_store.dart';
import '../remote/ssh/ssh_host_config.dart';
import '../remote/ssh/ssh_transport.dart';
import 'sessions_state.dart';
import 'read_list_epoch.dart';
import 'session_list_cache.dart';
import 'session_media_cache.dart';
import 'session_snapshot_cache.dart';
import 'persistence_scope.dart';
import 'login_sheet.dart';
import 'platform_state.dart' show isIosProvider;

export '../remote/link_status.dart' show HostLinkStatus, HostLinkPhase, HostLinkStep, HostLinkError, HostLinkErrorKind;
export '../remote/ssh/ssh_transport.dart' show PresentedHostKey;
export '../remote/relay/relay_backend.dart' show RelayHost, RelayTrust, RelayUser;
export '../remote/ssh/ssh_host_config.dart';

/// The four kinds of DSH host the app can talk to.
enum HostKind { local, ssh, relay, orca }

/// Identifies a host: the on-device engine, a saved SSH host, or a relay
/// (ds-harness-remote) device. Equality is by kind + id; [name] is only a
/// cached display name for relay hosts (their list lives on the server).
class HostRef {
  const HostRef._(this.kind, this.id, [this.name]);

  static const local = HostRef._(HostKind.local, 'local');

  const HostRef.ssh(String id) : this._(HostKind.ssh, id);

  const HostRef.relay(String id, {String? name}) : this._(HostKind.relay, id, name);

  const HostRef.orca(String id, {String? name}) : this._(HostKind.orca, id, name);

  final HostKind kind;
  final String id;
  final String? name;

  bool get isLocal => kind == HostKind.local;

  String encode() => jsonEncode({'kind': kind.name, 'id': id, if (name != null) 'name': name});

  static HostRef decode(String? raw) {
    if (raw == null || raw.isEmpty) return local;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return local;
      final id = map['id'];
      final name = map['name'];
      if (id is! String || id.isEmpty) return local;
      return switch (map['kind']) {
        'ssh' => HostRef.ssh(id),
        'relay' => HostRef.relay(id, name: name is String ? name : null),
        'orca' => HostRef.orca(id, name: name is String ? name : null),
        _ => local,
      };
    } catch (_) {
      return local;
    }
  }

  @override
  bool operator ==(Object other) => other is HostRef && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'HostRef(${kind.name}:$id)';
}

/// Chat-header label for a connection: "本机", "电脑 · SSH", "家里的 Mac · 远程", "电脑 · Orca".
String hostLabel(HostKind kind, String? name) => switch (kind) {
  HostKind.local => appL10n.commonThisPhone,
  HostKind.ssh => '${_short(name ?? appL10n.stateSshHost)} · SSH',
  HostKind.relay => appL10n.stateHostRemoteLabel(_short(name ?? appL10n.commonRemoteHost)),
  HostKind.orca => '${_short(name ?? 'Orca')} · Orca',
};

String _short(String name) {
  final t = name.trim();
  return t.length <= 14 ? t : '${t.substring(0, 13)}…';
}

// ── Secrets ──────────────────────────────────────────────────────────────────

/// Keystore-backed in the app; tests override with [MemorySecretStore].
final secretStoreProvider = Provider<SecretStore>((ref) => SecureSecretStore());

// ── Saved SSH hosts ──────────────────────────────────────────────────────────

class HostsState {
  const HostsState({this.ssh = const [], this.loaded = false});

  final List<SshHostConfig> ssh;
  final bool loaded;

  SshHostConfig? sshById(String id) {
    for (final h in ssh) {
      if (h.id == id) return h;
    }
    return null;
  }
}

/// Saved SSH hosts: configs in SharedPreferences, secrets in [SecretStore].
class HostsController extends Notifier<HostsState> {
  static const prefsKey = 'remote_ssh_hosts';

  SecretStore get _secrets => ref.read(secretStoreProvider);
  late Future<void> _loaded;

  @override
  HostsState build() {
    _loaded = _load();
    return const HostsState();
  }

  /// Completes once the saved list has been read (writes wait for it, so an
  /// early save can't clobber what's on disk).
  Future<void> get ready => _loaded;

  Future<void> _load() async {
    var hosts = const <SshHostConfig>[];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw != null) {
        final list = jsonDecode(raw);
        if (list is List) hosts = list.map(SshHostConfig.fromJson).whereType<SshHostConfig>().toList();
      }
    } catch (_) {
      // No preferences backend (tests) or a corrupt entry: start empty.
    }
    state = HostsState(ssh: hosts, loaded: true);
  }

  Future<bool> _persist(List<SshHostConfig> hosts) async {
    state = HostsState(ssh: List.unmodifiable(hosts), loaded: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(prefsKey, jsonEncode([for (final h in hosts) h.toJson()]));
    } catch (_) {
      return false;
    }
  }

  /// Adds or replaces [config]. With [secrets], stores the one matching the
  /// auth method and deletes the other kind, so a host never keeps a stale
  /// password next to its key.
  /// Returns the preferences write result. A false result does not undo the
  /// in-memory config or any completed secret operations.
  Future<bool> saveSsh(SshHostConfig config, {SshSecrets? secrets}) async {
    await _loaded;
    ref.read(readListCredentialEpochProvider.notifier).advance();
    if (secrets != null) await _writeSecrets(config, secrets);
    final hosts = [...state.ssh];
    final index = hosts.indexWhere((h) => h.id == config.id);
    if (index >= 0) {
      hosts[index] = config;
    } else {
      hosts.add(config);
    }
    return _persist(hosts);
  }

  Future<void> _writeSecrets(SshHostConfig config, SshSecrets secrets) async {
    final id = config.id;
    Future<void> put(String key, String? value) async {
      if (value == null || value.isEmpty) {
        await _secrets.delete(key);
      } else {
        await _secrets.write(key, value);
      }
    }

    await put(SshSecrets.attachTokenKey(id), config.dshMode == SshDshMode.attachOnly ? secrets.attachToken?.trim() : null);
    if (config.auth == SshAuthMethod.password) {
      await put(SshSecrets.passwordKey(id), secrets.password);
      await _secrets.delete(SshSecrets.privateKeyKey(id));
      await _secrets.delete(SshSecrets.passphraseKey(id));
    } else {
      await put(SshSecrets.privateKeyKey(id), secrets.privateKey?.trim());
      await put(SshSecrets.passphraseKey(id), secrets.passphrase);
      await _secrets.delete(SshSecrets.passwordKey(id));
    }
  }

  Future<SshSecrets> loadSecrets(String id) async {
    Future<String?> get(String key) async {
      try {
        return await _secrets.read(key);
      } catch (_) {
        return null;
      }
    }

    return SshSecrets(
      password: await get(SshSecrets.passwordKey(id)),
      privateKey: await get(SshSecrets.privateKeyKey(id)),
      passphrase: await get(SshSecrets.passphraseKey(id)),
      attachToken: await get(SshSecrets.attachTokenKey(id)),
    );
  }

  /// Removes the host, its secrets, and its locally persisted cache; switches
  /// back to 本机 if it was active.
  Future<void> removeSsh(String id) async {
    await _loaded;
    await _persist([...state.ssh.where((h) => h.id != id)]);
    for (final key in [SshSecrets.passwordKey(id), SshSecrets.privateKeyKey(id), SshSecrets.passphraseKey(id), SshSecrets.attachTokenKey(id)]) {
      try {
        await _secrets.delete(key);
      } catch (_) {}
    }
    unawaited(_clearSshCache(id));
    unawaited(ref.read(activeHostProvider.notifier).forget((h) => h == HostRef.ssh(id)));
  }

  Future<void> _clearSshCache(String hostId) async {
    try {
      final snapshots = await ref.read(sessionSnapshotCacheProvider.future);
      await snapshots.deleteHost(sshPersistenceAccount, hostId);
    } on Object {
      // Best-effort cache cleanup.
    }
    try {
      final lists = await ref.read(sessionListCacheProvider.future);
      await lists?.deleteHost(sshPersistenceAccount, hostId);
    } on Object {
      // Best-effort cache cleanup.
    }
    try {
      final media = await ref.read(sessionMediaCacheProvider.future);
      await media.deleteHost(sshPersistenceAccount, hostId);
    } on Object {
      // Best-effort cache cleanup.
    }
  }

  /// Trust on first use: remembers the key the person accepted.
  Future<void> pinHostKey(String id, PresentedHostKey key) async {
    final host = state.sshById(id);
    if (host == null) return;
    await saveSsh(host.copyWith(hostKeyType: () => key.type, hostKeyFingerprint: () => key.fingerprint));
  }

  /// Forgets the pinned key (after the person confirmed the machine changed).
  Future<void> resetHostKey(String id) async {
    final host = state.sshById(id);
    if (host == null) return;
    await saveSsh(host.copyWith(hostKeyType: () => null, hostKeyFingerprint: () => null));
  }
}

final hostsProvider = NotifierProvider<HostsController, HostsState>(HostsController.new);

// ── Active host ──────────────────────────────────────────────────────────────

/// Whether a cold start restores the last host. Manual connects and their
/// short-network-outage recovery are independent of this preference.
class RemoteAutoConnectController extends Notifier<bool> {
  static const prefsKey = 'remote_auto_connect_on_startup';
  late Future<void> _loaded;

  @override
  bool build() {
    _loaded = _load();
    return true;
  }

  Future<void> _load() async {
    try {
      final stored = (await SharedPreferences.getInstance()).getBool(prefsKey);
      if (stored != null && ref.mounted) state = stored;
    } catch (_) {}
  }

  Future<void> set(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    state = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }
}

final remoteAutoConnectProvider = NotifierProvider<RemoteAutoConnectController, bool>(RemoteAutoConnectController.new);

/// Reduces history payloads on supporting Remote Hosts, never live events.
/// Changes apply to the next client, so an active turn is not interrupted.
class RemoteCompactHistoryController extends Notifier<bool> {
  static const prefsKey = 'remote_compact_history';
  late Future<void> _loaded;

  @override
  bool build() {
    _loaded = _load();
    return false;
  }

  Future<void> get ready => _loaded;

  Future<void> _load() async {
    try {
      final stored = (await SharedPreferences.getInstance()).getBool(prefsKey);
      if (stored != null && ref.mounted) state = stored;
    } catch (_) {}
  }

  Future<void> set(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    state = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }
}

final remoteCompactHistoryProvider = NotifierProvider<RemoteCompactHistoryController, bool>(
  RemoteCompactHistoryController.new,
);

/// Which host the chat, session list and new chats use. Persisted.
class ActiveHostController extends Notifier<HostRef> {
  static const prefsKey = 'active_host';
  bool _touched = false;

  /// 默认已完成：子类 override [build]（测试的固定主机）不走恢复，ready 立即成立。
  Future<void> _loaded = Future.value();

  @override
  HostRef build() {
    // Read the startup preference now, so the remote hosts page shows the
    // stored value from its first frame.
    ref.read(remoteAutoConnectProvider);
    _loaded = _restore();
    return HostRef.local;
  }

  /// The startup host choice has settled, including a disabled auto-connect
  /// preference or an earlier explicit selection.
  Future<void> get ready => _loaded;

  Future<void> _restore() async {
    final owner = ref;
    try {
      final prefs = await SharedPreferences.getInstance();
      final restored = HostRef.decode(prefs.getString(prefsKey));
      final autoConnect = prefs.getBool(RemoteAutoConnectController.prefsKey) ?? true;
      if (!_touched && owner.mounted && autoConnect) state = restored;
    } catch (_) {
      // No preferences backend (tests): stay on 本机.
    }
  }

  /// Switches hosts. The open conversation belongs to the old host, so the
  /// chat goes back to "新对话".
  void select(HostRef host) {
    _touched = true;
    if (host == state && host.name == state.name) return;
    final changed = host != state;
    state = host;
    if (changed) ref.read(currentSessionProvider.notifier).select(null);
    unawaited(
      SharedPreferences.getInstance()
          .then((prefs) => prefs.setString(prefsKey, host.encode()))
          .catchError((_) => false),
    );
  }

  /// Hosts matching [gone] no longer exist (a deleted SSH host, a signed-out
  /// relay account): leave one in use for 本机, and drop one only saved for
  /// the next launch (with 连接上次使用的主机 off, this launch never used it).
  Future<void> forget(bool Function(HostRef host) gone) async {
    if (gone(state)) {
      select(HostRef.local);
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (gone(HostRef.decode(prefs.getString(prefsKey)))) await prefs.setString(prefsKey, HostRef.local.encode());
    } catch (_) {}
  }
}

final activeHostProvider = NotifierProvider<ActiveHostController, HostRef>(ActiveHostController.new);

/// 主机恢复（含启动自动连接）是否已完成。RootGate 在 iOS 上用它 gate 启动画面：
/// 恢复出远程主机前不闪"未选择主机"引导。
final activeHostReadyProvider = FutureProvider<bool>((ref) async {
  await ref.watch(activeHostProvider.notifier).ready;
  return true;
});

// ── DSH Remote (relay) account ───────────────────────────────────────────────

/// The DSH Remote server: null for the hosted agent.xcodex.vip, else a
/// self-hosted origin (an advanced option; it signs in with email + password).
class RelayServerController extends Notifier<String?> {
  static const prefsKey = 'remote_relay_server';
  bool _selectionRestored = false;
  bool _touched = false;

  @override
  String? build() {
    unawaited(_restore());
    return null;
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefsKey);
      if (!_touched && saved != null && saved.isNotEmpty) state = saved;
      _selectionRestored = true;
    } catch (_) {}
  }

  Future<void> _set(String? origin) async {
    _touched = true;
    _selectionRestored = true;
    if (origin == state) return;
    unawaited(ref.read(activeHostProvider.notifier).forget((h) => h.kind == HostKind.relay));
    state = origin;
    try {
      final prefs = await SharedPreferences.getInstance();
      origin == null ? await prefs.remove(prefsKey) : await prefs.setString(prefsKey, origin);
    } catch (_) {}
  }

  /// Back to agent.xcodex.vip (each server keeps its own sign-in).
  Future<void> useDefault() => ref.read(_relayServerActionsProvider).useDefault();

  /// Switches to [server] (a pairing code's Server, once the person agreed);
  /// each Server keeps its own sign-in. Throws [HostLinkError] when invalid.
  Future<void> useServer(String server) => ref.read(_relayServerActionsProvider).useServer(server);

  /// Switches to [server] (normalized; throws [HostLinkError] when invalid)
  /// and signs in there with email + password.
  Future<void> loginWithPassword({required String server, required String email, required String password}) =>
      ref.read(_relayServerActionsProvider).loginWithPassword(server: server, email: email, password: password);
}

// Commands need their own Ref: the backend watches the server state, so the
// server notifier cannot read/invalidate its downstream providers. This provider
// does not watch the selection and remains alive when a login sheet closes.
final _relayServerActionsProvider = Provider<_RelayServerActions>(_RelayServerActions.new);

class _RelayServerActions {
  _RelayServerActions(this.ref);

  final Ref ref;
  int _operation = 0;

  bool _owns(int operation, String? selection) =>
      ref.mounted && operation == _operation && ref.read(relayServerProvider) == selection;

  Future<void> useDefault() async {
    final operation = ++_operation;
    await ref.read(relayServerProvider.notifier)._set(null);
    if (_owns(operation, null)) ref.invalidate(relayAccountProvider);
  }

  Future<void> useServer(String server) async {
    final origin = DshRemoteRelayBackend.normalizeServer(server);
    final selection = origin == defaultRelayServer ? null : origin;
    final operation = ++_operation;
    await ref.read(relayServerProvider.notifier)._set(selection);
    if (_owns(operation, selection)) ref.invalidate(relayAccountProvider);
  }

  Future<void> loginWithPassword({required String server, required String email, required String password}) async {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    final origin = DshRemoteRelayBackend.normalizeServer(server);
    final selection = origin == defaultRelayServer ? null : origin;
    final operation = ++_operation;
    await ref.read(relayServerProvider.notifier)._set(selection);
    // Persistence may yield to another server action, including A -> B -> A.
    // Never resolve a retired request against the newly selected backend.
    if (!_owns(operation, selection)) {
      throw HostLinkError(HostLinkErrorKind.other, appL10n.remoteSignInCancelled);
    }
    final backend = ref.read(relayBackendProvider);
    await backend.loginWithPassword(email.trim(), password);
    // The captured account may have completed successfully after selection
    // changed. Keep that result, but do not rebuild/cancel its successor login.
    if (_owns(operation, selection) && identical(backend, ref.read(relayBackendProvider))) {
      ref.invalidate(relayAccountProvider);
    }
  }
}

const defaultRelayServer = 'https://agent.xcodex.vip';

final relayServerProvider = NotifierProvider<RelayServerController, String?>(RelayServerController.new);

/// The relay client (`packages/dsh_remote`) for the chosen server. Tests
/// override with a fake; [UnavailableRelayBackend] turns the native relay off.
final relayBackendProvider = Provider<RelayBackend>((ref) {
  final history = ref.read(remoteCompactHistoryProvider.notifier);
  final backend = DshRemoteRelayBackend(
    secrets: ref.watch(secretStoreProvider),
    serverUrl: ref.watch(relayServerProvider),
    clientVersion: AppInfo.version.split('+').first,
    peerConnector: flutterPeerConnector,
    loadCompactHistory: () async {
      await history.ready;
      return ref.read(remoteCompactHistoryProvider);
    },
  );
  ref.listen<bool>(
    remoteCompactHistoryProvider,
    (_, enabled) => backend.compactHistory = enabled,
    fireImmediately: true,
  );
  // The old default-off preference no longer controls automatic transport selection.
  unawaited(
    SharedPreferences.getInstance().then((prefs) => prefs.remove('remote_direct_p2p')).catchError((_) => false),
  );
  if (ref.watch(isIosProvider)) {
    final selection = ref.read(relayServerProvider);
    bool selected() => ref.mounted && ref.read(relayServerProvider.notifier)._selectionRestored &&
        ref.read(relayServerProvider) == selection;
    ref.onDispose(bindWatchPairChannel((fields) => backend.account.approveWatch(fields, selected)));
  }
  ref.onDispose(() => unawaited(backend.close()));
  return backend;
});

/// Opens the login page: a Custom Tab on Android (Google sign-in refuses
/// WebViews), the browser elsewhere.
typedef UrlOpener = Future<bool> Function(Uri url);

final urlOpenerProvider = Provider<UrlOpener>(
  (ref) => (url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.inAppBrowserView);
    } catch (_) {
      return launchUrl(url, mode: LaunchMode.externalApplication);
    }
  },
);

/// 登录页容器。iOS 走原生 ASWebAuthenticationSession（`dsh/auth` 通道，
/// `DshGoChannels.swift` 呈现）；非 iOS 或没有原生侧时 `show` 返回 null，
/// 控制器回落到 [urlOpenerProvider] 打开外部浏览器（行为与改动前一致）。
/// 桌面/测试宿主上必须返回 const 的 [LoginSheet.unsupported]——构造
/// [PlatformLoginSheet] 会调 MethodChannel（`setMethodCallHandler`），桌面没有
/// 原生侧就抛 MissingPluginException，在已完成的测试里变成未处理异常。
/// 测试 override 这个 provider 注入假实现，覆盖四种 sheet 场景。
final loginSheetProvider = Provider<LoginSheet>((ref) {
  if (!ref.watch(isIosProvider)) return LoginSheet.unsupported;
  final sheet = PlatformLoginSheet();
  ref.onDispose(sheet.dispose);
  return sheet;
});

class RelayAccountState {
  const RelayAccountState({
    this.available = false,
    this.server = '',
    this.user,
    this.hosts = const [],
    this.providers = const [],
    this.loggingIn = false,
    this.loginUrl,
    this.refreshing = false,
    this.hostsFailed = false,
    this.error,
  });

  final bool available;
  final String server;
  final RelayUser? user;
  final List<RelayHost> hosts;

  /// Providers the Server offers for browser sign-in ([RelayAuthProvider.id]
  /// is what [RelayAccountController.login] takes).
  final List<RelayAuthProvider> providers;

  /// A browser login is waiting for the account to authorize this device.
  final bool loggingIn;
  final Uri? loginUrl;
  final bool refreshing;

  /// The last host listing failed: [hosts] is stale, or empty without
  /// meaning "no hosts".
  final bool hostsFailed;
  final String? error;

  bool get signedIn => user != null;

  RelayHost? hostById(String id) {
    for (final h in hosts) {
      if (h.id == id) return h;
    }
    return null;
  }

  RelayAccountState copyWith({
    RelayUser? Function()? user,
    List<RelayHost>? hosts,
    List<RelayAuthProvider>? providers,
    bool? loggingIn,
    Uri? Function()? loginUrl,
    bool? refreshing,
    bool? hostsFailed,
    String? Function()? error,
  }) => RelayAccountState(
    available: available,
    server: server,
    user: user != null ? user() : this.user,
    hosts: hosts ?? this.hosts,
    providers: providers ?? this.providers,
    loggingIn: loggingIn ?? this.loggingIn,
    loginUrl: loginUrl != null ? loginUrl() : this.loginUrl,
    refreshing: refreshing ?? this.refreshing,
    hostsFailed: hostsFailed ?? this.hostsFailed,
    error: error != null ? error() : this.error,
  );
}

/// DSH Remote account: login via browser + polling, host list with presence.
class RelayAccountController extends AsyncNotifier<RelayAccountState> {
  RelayLoginSession? _login;
  int _epoch = 0;

  RelayBackend get _backend => ref.read(relayBackendProvider);

  @override
  Future<RelayAccountState> build() async {
    final backend = ref.watch(relayBackendProvider);
    _cancelPendingLogin();
    ref.onDispose(_cancelPendingLogin);
    final base = RelayAccountState(available: backend.available, server: backend.serverLabel);
    if (!backend.available) return base;
    final RelayUser? user;
    try {
      user = await backend.currentUser();
    } catch (_) {
      // Unreadable credentials (or no Keystore, in tests): signed out.
      return base;
    }
    if (user == null) return base.copyWith(providers: await _loginProviders(backend));
    try {
      return base.copyWith(user: () => user, hosts: await backend.listHosts());
    } catch (_) {
      return base.copyWith(user: () => user, hostsFailed: true);
    }
  }

  RelayAccountState get _now => state.value ?? const RelayAccountState();

  bool _isCurrent(int epoch, RelayBackend backend) => ref.mounted && epoch == _epoch && identical(backend, _backend);

  void _cancelPendingLogin() {
    _epoch++;
    final session = _login;
    _login = null;
    session?.cancel();
  }

  Future<void> _signedOut(int epoch, RelayBackend backend) async {
    state = AsyncData(
      _now.copyWith(user: () => null, hosts: const [], loggingIn: false, loginUrl: () => null, refreshing: false),
    );
    final providers = await _loginProviders(backend);
    if (_isCurrent(epoch, backend)) state = AsyncData(_now.copyWith(providers: providers));
  }

  /// The Server's sign-in providers; an unreachable Server (or one too old
  /// to list them) just means the email sign-in path.
  static Future<List<RelayAuthProvider>> _loginProviders(RelayBackend backend) async {
    try {
      return await backend.loginProviders();
    } catch (_) {
      return const [];
    }
  }

  /// Opens the sign-in page of [providerId] (default: the Server's first
  /// provider) and waits for the account to authorize this device.
  Future<void> login({String? providerId}) => _startLogin(() => _backend.login(providerId: providerId));

  /// The xcodex account's browser device sign-in: opens the Server's login
  /// page, waits for the account to authorize this device, and stores the
  /// device credentials the exchange returns.
  Future<void> startDeviceLogin() => _startLogin(_backend.startDeviceLogin);

  Future<void> _startLogin(Future<RelayLoginSession> Function() openSession) async {
    if (_now.loggingIn) return;
    final backend = _backend;
    final epoch = ++_epoch;
    ref.read(readListCredentialEpochProvider.notifier).advance();
    state = AsyncData(_now.copyWith(loggingIn: true, error: () => null));
    StreamSubscription<String>? sheetClosed;
    // The presentation id of the login sheet currently on screen; only its own
    // dismissal cancels THIS login (评审点 4: a stale close from a superseded
    // login never matches).
    String? sheetId;
    try {
      final session = await openSession();
      // Cancellation may finish this future before the browser returns, or
      // while an obsolete login is still creating its server session.
      session.completed.ignore();
      if (!_isCurrent(epoch, backend)) {
        session.cancel();
        return;
      }
      _login = session;
      state = AsyncData(_now.copyWith(loginUrl: () => session.loginUrl));
      // iOS: App 内系统授权页。用户下滑授权页（或网页重定向回 callback scheme）
      // 取消这次登录。只响应与当前呈现 id 匹配的 close——登录早已成功、或这是被
      // 顶替登录的迟到 close 时 id 不匹配，不会误取消（评审点 4）。
      // 非 iOS / 无原生侧: 回落到外部浏览器，那里没有 close 事件可监听。
      final sheet = ref.read(loginSheetProvider);
      if (ref.read(isIosProvider)) {
        sheetClosed = sheet.closed.listen((id) {
          if (_login == null) return;
          if (id != sheetId) return;
          cancelLogin();
        });
      }
      final String? opened = ref.read(isIosProvider)
          ? await sheet.show(session.loginUrl)
          : (await ref.read(urlOpenerProvider)(session.loginUrl) ? 'external' : null);
      if (!_isCurrent(epoch, backend)) return;
      if (opened == null) {
        // 呈现失败：结束这次登录并允许立即重试（不再傻等轮询）。
        cancelLogin();
        if (ref.mounted) state = AsyncData(_now.copyWith(error: () => appL10n.stateHostBrowserFailed));
        return;
      }
      sheetId = opened;
      final user = await session.completed;
      if (!_isCurrent(epoch, backend)) return;
      // 登录成功：立即切到已登录，不等 listHosts（主机列表留给账号页/远程页
      // 各自的 refresh 触发）。系统授权页此时仍挂着（ASWeb 无程序化 dismiss）；
      // 用户随后下滑触发的 close 携带的就是这个 _sheetId，但此刻 _login 已在
      // finally 清空，被上面的 _login == null 守卫忽略，不会误判为取消。
      state = AsyncData(_now.copyWith(user: () => user, loggingIn: false, loginUrl: () => null));
      // refresh() 在 state 写完之后再调——它检查 _now.signedIn，先调会在 user 写入前
      // 提前返回，listHosts 永远不跑，登录后的主机列表就出不来。
      unawaited(refresh());
    } catch (e) {
      if (!_isCurrent(epoch, backend)) return;
      state = AsyncData(
        _now.copyWith(
          loggingIn: false,
          loginUrl: () => null,
          error: () => e is HostLinkError ? e.message : appL10n.stateSignInFailed,
        ),
      );
    } finally {
      unawaited(sheetClosed?.cancel());
      if (_isCurrent(epoch, backend)) _login = null;
    }
  }

  void cancelLogin() {
    _cancelPendingLogin();
    state = AsyncData(_now.copyWith(loggingIn: false, loginUrl: () => null));
  }

  Future<void> logout() async {
    final backend = _backend;
    _cancelPendingLogin();
    final epoch = _epoch;
    ref.read(readListCredentialEpochProvider.notifier).advance();
    await backend.logout();
    if (!_isCurrent(epoch, backend)) return;
    // The signed-out account's cached snapshots are no longer anyone's: drop
    // them before _signedOut nulls the user id (which is the cache's key).
    unawaited(_clearCacheForCurrentAccount());
    unawaited(ref.read(activeHostProvider.notifier).forget((h) => h.kind == HostKind.relay));
    await _signedOut(epoch, backend);
  }

  Future<void> _clearCacheForCurrentAccount() async {
    final accountId = _now.user?.id;
    if (accountId == null || accountId.isEmpty) return;
    // Capture both caches before sign-out changes the account-scoped list
    // provider. The controller can be disposed while disk I/O is pending.
    final snapshots = ref.read(sessionSnapshotCacheProvider.future);
    final lists = ref.read(sessionListCacheProvider.future);
    final media = ref.read(sessionMediaCacheProvider.future);
    await Future.wait<void>([
      snapshots.then((cache) => cache.clearAccount(accountId)).catchError((Object _) {}),
      lists
          .then((cache) async {
            await cache?.clearAccount(accountId);
          })
          .catchError((Object _) {}),
      media.then((cache) => cache.clearAccount(accountId)).catchError((Object _) {}),
    ]);
  }

  /// After the relay refused the login: back to the login card if the
  /// account really is signed out.
  Future<void> recheck() async {
    if (_now.loggingIn) return;
    final backend = _backend;
    final epoch = _epoch;
    final RelayUser? user;
    try {
      user = await backend.currentUser();
    } catch (_) {
      return; // unreadable credentials don't prove a sign-out
    }
    if (_isCurrent(epoch, backend) && user == null) await _signedOut(epoch, backend);
  }

  Future<void> refresh() async {
    if (!_now.signedIn || _now.refreshing) return;
    final backend = _backend;
    final epoch = _epoch;
    state = AsyncData(_now.copyWith(refreshing: true));
    try {
      final hosts = await backend.listHosts(refresh: true);
      if (!_isCurrent(epoch, backend)) return;
      state = AsyncData(_now.copyWith(hosts: hosts, hostsFailed: false, refreshing: false, error: () => null));
    } catch (_) {
      if (!_isCurrent(epoch, backend)) return;
      await recheck();
      if (_isCurrent(epoch, backend)) state = AsyncData(_now.copyWith(refreshing: false, hostsFailed: true));
    }
  }
}

final relayAccountProvider = AsyncNotifierProvider<RelayAccountController, RelayAccountState>(
  RelayAccountController.new,
);
