import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/activity_registry.dart';
import '../../../core/log.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/config/backup_container.dart';
import '../../../services/config/backup_selection.dart';
import '../../../services/config/backup_staging.dart';
import '../../../services/config/backup_v3.dart';
import '../../../services/config/config_service.dart';
import '../../../services/config/config_service_provider.dart';
import '../../../services/crypto/common_passwords.dart';
import '../../../services/crypto/passphrase_policy.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/file_type_groups.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/min_row_height.dart';
import '../../../ui/widgets/save_location.dart';
import '../backup_settings_screen.dart';
import '../widgets/settings_section.dart';
import 'backup_flow.dart';
import 'backup_history_picker.dart';
import 'widgets/backup_history_scope_row.dart';
import 'widgets/backup_layout.dart';
import 'widgets/backup_passphrase_rules_grid.dart';

class BackupExportScreen extends ConsumerStatefulWidget {
  const BackupExportScreen({super.key});

  @override
  ConsumerState<BackupExportScreen> createState() => _BackupExportScreenState();
}

class _BackupExportScreenState extends ConsumerState<BackupExportScreen> {
  bool _settings = true;
  bool _providers = true;
  bool _keys = false;
  final _selected = <String, Set<String>?>{
    'chat': null,
    'drawing': {},
    'call': {},
  };
  Set<String> _textOnly = {};
  List<Map<String, dynamic>> _entries = [];
  final _histories = <String, List<Map<String, dynamic>>>{};
  final _pass = TextEditingController();
  final _repeat = TextEditingController();
  bool _visible = false;
  bool _loading = true;
  bool _starting = false;
  bool _running = false;
  BackupProgress _progress = const BackupProgress(
    phase: BackupPhase.preparing,
    fraction: 0,
  );
  BackupCancellation? _cancel;
  Directory? _mobileDirectory;
  String? _savedPath;
  int _savedBytes = 0;
  bool _handedOff = false;
  // A share sheet is opening or open and hasn't answered: Share backup waits,
  // since a second sheet would empty the first one's copy of the file; Done
  // stays available, as Android may never answer (REG-247.20).
  bool _sharing = false;
  // The last share sheet failed to open; the done card says so.
  bool _shareFailed = false;
  String? _error;
  Map<String, int> _sectionBytes = const {};
  int? _operationContentBytes;
  final _clock = Stopwatch()..start();
  int _lastUpdate = 0;

  bool get _mobile =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    _loadPreview();
    CommonPasswords.load().then(
      (_) {
        if (mounted) setState(() {});
      },
      onError: (Object e, StackTrace s) =>
          AppLog.error('backup', 'password list preload failed', e, s),
    );
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _pass.dispose();
    _repeat.dispose();
    unawaited(_discardMobileFile());
    super.dispose();
  }

  Future<void> _discardMobileFile() async {
    final directory = _mobileDirectory;
    _mobileDirectory = null;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  Future<void> _loadPreview() async {
    try {
      final cancellation = BackupCancellation();
      _cancel = cancellation;
      Map<String, int> sizes = const {};
      final service = ref.read(configServiceProvider);
      final plan = await service.prepareBackup(
        const BackupSelection(chatIds: null, drawIds: null, callIds: null),
        cancellation: cancellation,
        onEstimatedSectionSizes: (value) => sizes = value,
      );
      if (mounted) {
        setState(() {
          _entries = (plan.header['entries'] as List)
              .cast<Map<String, dynamic>>();
          _histories.clear();
          for (final entry in _entries) {
            _histories
                .putIfAbsent(entry['kind'] as String, () => [])
                .add(entry);
          }
          _sectionBytes = sizes;
          _loading = false;
        });
      }
    } on BackupCancelled {
      return;
    } catch (e, s) {
      AppLog.error('backup', 'preview failed', e, s);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = AppLocalizations.of(context).backupExportFailed;
        });
      }
    }
  }

  void _retry() {
    setState(() {
      _error = null;
      _savedPath = null;
      _loading = _sectionBytes.isEmpty;
    });
    if (_loading) unawaited(_loadPreview());
  }

  List<Map<String, dynamic>> _history(String kind) =>
      _histories[kind] ?? const [];
  bool _contains(Map<String, dynamic> entry) =>
      _selected[entry['kind']]?.contains(entry['id']) ?? true;
  int _bytes(Map<String, dynamic> entry) =>
      (entry[_textOnly.contains('${entry['kind']}:${entry['id']}')
              ? 'textBytes'
              : 'bytes']
          as int?) ??
      0;
  int get _size =>
      (_settings ? (_sectionBytes['settings'] ?? 0) : 0) +
      (_providers || _keys ? (_sectionBytes['providers'] ?? 0) : 0) +
      _entries.where(_contains).fold<int>(0, (sum, e) => sum + _bytes(e));
  bool get _any => _settings || _providers || _keys || _entries.any(_contains);

  String? _reason(AppLocalizations l10n) {
    if (!_any) return l10n.backupNothingSelected;
    if (!isPassphraseStrongEnough(_pass.text)) return l10n.backupPolicyUnmet;
    if (_pass.text != _repeat.text) return l10n.backupPassphrasesMismatch;
    return null;
  }

  Future<void> _pick(String kind, String title) async {
    final entries = _history(kind);
    final result = await showBackupHistoryPicker(
      context,
      title: title,
      entries: entries,
      selected:
          _selected[kind] ?? entries.map((e) => e['id'] as String).toSet(),
      textOnly: _textOnly,
    );
    if (result != null && mounted) {
      setState(() {
        _selected[kind] = result.ids;
        _textOnly = result.textOnly;
      });
    }
  }

  void _onProgress(BackupProgress progress) {
    final now = _clock.elapsedMilliseconds;
    if (_progress.phase == progress.phase &&
        _progress.kind == progress.kind &&
        progress.fraction != 1 &&
        now - _lastUpdate < 100) {
      return;
    }
    _lastUpdate = now;
    if (mounted) setState(() => _progress = progress);
  }

  /// Opens the share sheet for the saved file and, when a target is chosen,
  /// records the handoff. Nothing waits on it: Android may never answer
  /// (Buddy chosen in its own sheet before it was left out), so the export is
  /// finished, and its backup token released, once the file is written; only
  /// Share backup waits for the answer.
  Future<void> _share() async {
    final path = _savedPath;
    if (path == null || _sharing) return;
    final settings = ref.read(settingsRepoProvider);
    setState(() {
      _sharing = true;
      _shareFailed = false;
    });
    final ShareResult result;
    try {
      result = await SharePlus.instance.share(
        ShareParams(files: [XFile(path)], subject: p.basename(path)),
      );
    } on Object catch (e, s) {
      // The file stays saved; the page says so and offers Share backup again.
      AppLog.error('backup', 'share failed', e, s);
      if (mounted) {
        setState(() {
          _sharing = false;
          _shareFailed = true;
        });
      }
      return;
    }
    if (mounted) setState(() => _sharing = false);
    if (result.status == ShareResultStatus.dismissed || _handedOff) return;
    await settings.setString(
      lastBackupKey,
      jsonEncode({
        'at': DateTime.now().millisecondsSinceEpoch,
        'bytes': _savedBytes,
      }),
    );
    if (mounted) setState(() => _handedOff = true);
  }

  Future<void> _export() async {
    if (_starting || _running) return;
    // The exclusive token covers the save dialog too: an OS-opened backup
    // waits, and nothing else may start writing before the export reads.
    await ActivityRegistry.instance.runExclusive(Activity.backup, _write);
  }

  Future<void> _write() async {
    // Created before the save dialog, which already counts as running: a quit
    // confirmed while it is open must stop the export from starting.
    final cancellation = BackupCancellation();
    _cancel = cancellation;
    setState(() => _starting = true);
    final l10n = AppLocalizations.of(context);
    // Stamped with the save's date and time, as every save Buddy names is,
    // so a second backup into one folder never replaces the first (owner,
    // 2026-11-25, XC-70.6 A).
    final filename = stampedFileName(BackupContainer.baseName);
    final settings = ref.read(settingsRepoProvider);
    final passphrase = _pass.text;
    try {
      String path;
      if (_mobile) {
        await _discardMobileFile();
        _mobileDirectory = await (await getTemporaryDirectory()).createTemp(
          mobileBackupFolderPrefix,
        );
        path = p.join(_mobileDirectory!.path, filename);
      } else {
        final location = await chooseSaveLocation(
          settings: settings,
          suggestedName: filename,
          acceptedTypeGroups: [
            FileTypeGroups.labeled(backupTypeGroup, l10n.fileFilterBackup),
          ],
        );
        if (location == null || !mounted) return;
        path = location.path;
      }
      if (!mounted) return;
      cancellation.check();
      setState(() {
        _running = true;
        _operationContentBytes = _size;
        _error = null;
        _progress = const BackupProgress(
          phase: BackupPhase.preparing,
          fraction: 0,
        );
      });
      final service = ref.read(configServiceProvider);
      final plan = await service.prepareBackup(
        BackupSelection(
          settings: _settings,
          providers: _providers,
          secrets: _keys,
          chatIds: _selected['chat'],
          drawIds: _selected['drawing'],
          callIds: _selected['call'],
          textOnly: _textOnly,
        ),
        cancellation: cancellation,
        onProgress: _onProgress,
        previewSizes: {for (final e in _entries) '${e['kind']}:${e['id']}': e},
      );
      await service.exportBackup(
        File(path),
        plan,
        passphrase,
        iterations: ref.read(backupExportIterationsProvider),
        cancellation: cancellation,
        onProgress: _onProgress,
      );
      final bytes = await File(path).length();
      _savedPath = path;
      _savedBytes = bytes;
      _handedOff = false;
      _shareFailed = false;
      // This records a reported handoff, never guarantees destination storage.
      if (_mobile) {
        if (!mounted) return;
        unawaited(_share());
      } else {
        await settings.setString(
          lastBackupKey,
          jsonEncode({
            'at': DateTime.now().millisecondsSinceEpoch,
            'bytes': bytes,
          }),
        );
        _handedOff = true;
      }
      if (mounted) {
        _pass.clear();
        _repeat.clear();
        _visible = false;
      }
    } on BackupCancelled {
      await _discardMobileFile();
    } catch (e, s) {
      AppLog.error('backup', 'export failed', e, s);
      if (mounted) _error = l10n.backupExportFailed;
    } finally {
      if (mounted) {
        setState(() {
          _starting = false;
          _running = false;
        });
      } else {
        await _discardMobileFile();
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ActivityRegistry.instance,
    builder: (context, _) => _buildPage(context),
  );

  Widget _historyRow(BackupKind kind, String title) {
    final l10n = AppLocalizations.of(context);
    final key = kind.name;
    final entries = _history(key);
    final ids = _selected[key];
    final count = ids == null
        ? entries.length
        : entries.where((e) => ids.contains(e['id'])).length;
    final bytes = entries
        .where(_contains)
        .fold<int>(0, (sum, e) => sum + _bytes(e));
    return BackupHistoryScopeRow(
      title: title,
      summary: count == 0
          ? l10n.backupHistoryNone(entries.length)
          : l10n.backupHistoryCount(count, entries.length, backupSize(bytes)),
      empty: entries.isEmpty,
      value: count == 0
          ? false
          : count == entries.length
          ? true
          : null,
      onChoose: () => _pick(key, title),
      onToggle: () => setState(
        () => _selected[key] = count == entries.length && count > 0
            ? <String>{}
            : null,
      ),
    );
  }

  Widget _includeSection(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionLabel(label: l10n.backupInclude),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: StackedRows(
          // Rows stacked as boxes under full-width dividers (owner, 2026-11-20),
          // each 72 px or more, its highlight filling it (owner, 2026-11-27,
          // SET51.17-SCOPE B).
          child: Column(
            children: [
              FilledMinCheckRow(
                tile: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(l10n.backupAppSettings),
                  subtitle: Text(l10n.backupAppSettingsDesc),
                  value: _settings,
                  onChanged: (value) =>
                      setState(() => _settings = value == true),
                ),
              ),
              const Divider(height: 1),
              FilledMinCheckRow(
                tile: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(l10n.backupProviders),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.backupProvidersDesc),
                      if (_keys)
                        Text(
                          l10n.backupProvidersRequired,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                    ],
                  ),
                  value: _providers || _keys,
                  onChanged: _keys
                      ? null
                      : (value) => setState(() => _providers = value == true),
                ),
              ),
              const Divider(height: 1),
              FilledMinCheckRow(
                tile: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(l10n.backupSecrets),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(l10n.backupSecretsDesc),
                      if (_keys) ...[
                        const SizedBox(height: AppSpacing.sm),
                        BackupNotice(text: l10n.backupSecretsWarning),
                      ],
                    ],
                  ),
                  value: _keys,
                  onChanged: (value) => setState(() => _keys = value == true),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: AppSpacing.lg),
      SettingsSectionLabel(label: l10n.backupHistorySection),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: _loading
            ? Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                // A pill, as the progress bar (owner, 2026-11-15, R6 A).
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  child: const LinearProgressIndicator(),
                ),
              )
            : Column(
                children: [
                  _historyRow(BackupKind.chat, l10n.backupChatHistory),
                  const Divider(height: 1),
                  _historyRow(BackupKind.drawing, l10n.backupDrawHistory),
                  const Divider(height: 1),
                  _historyRow(BackupKind.call, l10n.backupCallHistory),
                ],
              ),
      ),
    ],
  );

  Widget _passphraseSection(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionLabel(label: l10n.backupPassphraseLabel),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.backupPassphraseHint,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              LayoutBuilder(
                builder: (context, constraints) => TextField(
                  controller: _pass,
                  obscureText: !_visible,
                  // Shown, it is still a secret: the keyboard may not correct or
                  // learn it, nor curl its quotes and dashes (DATA-53 line 1).
                  // Suggestions stay on: off, Android types the field as a
                  // visible password, and many Chinese keyboards then type only
                  // Latin letters.
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  onChanged: (_) => setState(() {}),
                  decoration: backupPassphraseDecoration(
                    labelText: l10n.backupPassphraseRequired,
                    labelGrowth: backupPassphraseLabelGrowth(
                      context,
                      l10n.backupPassphraseRequired,
                      constraints.maxWidth,
                    ),
                    suffixIcon: IconButton(
                      tooltip: _visible
                          ? l10n.backupHidePassphrase
                          : l10n.backupShowPassphrase,
                      icon: Icon(
                        _visible ? AppIcons.secretHide : AppIcons.secretShow,
                      ),
                      onPressed: () => setState(() => _visible = !_visible),
                    ),
                  ),
                  contextMenuBuilder: appTextContextMenu,
                ),
              ),
              const SizedBox(height: AppSpacing.sm + AppSpacing.xs),
              LayoutBuilder(
                builder: (context, constraints) => TextField(
                  controller: _repeat,
                  obscureText: !_visible,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  onChanged: (_) => setState(() {}),
                  decoration: backupPassphraseDecoration(
                    labelText: l10n.backupRepeatPassphrase,
                    labelGrowth: backupPassphraseLabelGrowth(
                      context,
                      l10n.backupRepeatPassphrase,
                      constraints.maxWidth,
                    ),
                    errorText:
                        _repeat.text.isNotEmpty && _repeat.text != _pass.text
                        ? l10n.backupPassphrasesMismatch
                        : null,
                  ),
                  contextMenuBuilder: appTextContextMenu,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              BackupPassphraseRulesGrid(passphrase: _pass.text),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _buildPage(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final reason = _reason(l10n);
    // Its own export holds the token while the save dialog is open.
    final busy = _starting
        ? null
        : backupBusyMessage(l10n, ActivityRegistry.instance.blockingBackup);
    final path = _savedPath;
    final Widget content;
    Widget? bottom;
    String? notice;
    if (_running) {
      content = BackupWorkingView(
        progress: _progress,
        contentBytes: _operationContentBytes,
        onCancel: () => _cancel?.cancel(),
      );
    } else if (_error != null) {
      content = BackupDoneView(
        title: l10n.backupExportFailed,
        details: _error!,
        error: true,
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.backupImportCancel),
          ),
          FilledButton(onPressed: _retry, child: Text(l10n.backupTryAgain)),
        ],
      );
    } else if (path != null) {
      content = BackupDoneView(
        title: _handedOff ? l10n.backupSaved : l10n.backupNotShared,
        details: _shareFailed ? l10n.backupShareFailed : '',
        receipt: BackupFileReceipt(
          name: p.basename(path),
          size: backupSize(_savedBytes),
        ),
        actions: [
          if (_mobile && !_handedOff)
            FilledButton(
              onPressed: _sharing ? null : _share,
              child: Text(l10n.backupShare),
            )
          else
            OutlinedButton(
              onPressed: !_mobile
                  ? () => showBackupFile(path)
                  : _sharing
                  ? null
                  : _share,
              child: Text(_mobile ? l10n.backupShare : l10n.backupShowFile),
            ),
          if (_mobile && !_handedOff)
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.backupDone),
            )
          else
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.backupDone),
            ),
        ],
      );
    } else {
      content = BackupTwoColumns(
        left: _includeSection(l10n),
        right: _passphraseSection(l10n),
      );
      notice = busy;
      bottom = BackupBottomBar(
        summary: _loading
            ? l10n.backupCalculatingSize
            : l10n.backupAboutSize(backupSize(_size)),
        supporting: reason,
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.sm + AppSpacing.actionGap,
              ),
            ),
            onPressed: _starting || _loading || reason != null || busy != null
                ? null
                : _export,
            child: Text(
              _mobile ? l10n.backupExportBtnMobile : l10n.backupExportBtn,
            ),
          ),
        ],
      );
    }
    return BackupFlowScaffold(
      title: l10n.backupBackUp,
      running: _running,
      starting: _starting,
      onCancel: () => _cancel?.cancel(),
      bottom: bottom,
      notice: notice,
      child: content,
    );
  }
}
