import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../app/app_restart_scope.dart';
import '../../../core/activity_registry.dart';
import '../../../core/log.dart';
import '../../../core/remote_endpoint.dart';
import '../../../core/text_cut.dart';
import '../../../data/db/database_provider.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/config/backup_container.dart';
import '../../../services/config/backup_v3.dart';
import '../../../services/config/config_service.dart';
import '../../../services/config/config_service_provider.dart';
import '../../../services/incoming/incoming_file_service.dart';
import '../../../services/notification/report.dart';
import '../../../services/search/search_config.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/choice_card.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/min_row_height.dart';
import '../../agents/skill_conflict_dialog.dart';
import '../widgets/settings_section.dart';
import 'backup_file_picker.dart';
import 'backup_flow.dart';
import 'backup_history_picker.dart';
import 'widgets/backup_history_scope_row.dart';
import 'widgets/backup_layout.dart';
import 'widgets/destination_consent_tile.dart';

class BackupRestoreFile {
  const BackupRestoreFile(this.path, {this.incoming = false});
  final String path;

  /// See [BackupRestoreScreen.incoming].
  final bool incoming;
}

class BackupRestoreScreen extends ConsumerStatefulWidget {
  const BackupRestoreScreen({
    super.key,
    required this.filePath,
    this.incoming = false,
  });
  final String filePath;

  /// Whether [filePath] is Buddy's inbox copy (Open with, Share, or Android's
  /// backup picker), which the page deletes when it closes or the user picks
  /// another file. Its name is the file's own, so the page shows it.
  final bool incoming;

  @override
  ConsumerState<BackupRestoreScreen> createState() =>
      _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends ConsumerState<BackupRestoreScreen> {
  late String _path = widget.filePath;
  // Whether [_path] is an inbox copy this page deletes (see
  // [BackupRestoreScreen.incoming]).
  late bool _ownsCopy = widget.incoming;
  // Change file… is waiting for the picked file: on Android, for Buddy's own
  // copy of it. The file card says so and the page's actions wait (REG-239).
  bool _picking = false;
  // The user typed in the passphrase field while [_picking]: the text is for
  // the file on its way, so its landing keeps it (REG-249 line 3).
  bool _typedWhilePicking = false;
  // The running pick was started from the file card's Change file…, so its
  // line shows there, where the tap was, also beside the error card; one
  // from the error card's Choose another file… shows it under that card's
  // buttons (owner, 2026-11-13, REG-249.14, recommended option).
  bool _pickFromFileCard = false;
  // The busy line in the file card and the error card's, for the scroll that
  // brings a pick's line into view.
  final _fileBusyLine = GlobalKey();
  final _errorBusyLine = GlobalKey();
  // Counts the unlocks and restores started, so a pick that lands after one
  // started is dropped rather than applied under it (REG-239).
  int _started = 0;
  int? _fileBytes;
  final _pass = TextEditingController();
  final _keyCache = BackupKeyCache();
  bool _visible = false;
  bool _unlocking = false;
  bool _running = false;
  bool _wrong = false;
  String? _error;
  Map<String, dynamic>? _header;
  Set<String> _scopes = {};
  final _scopeSizes = <String, int>{};
  final _histories = <String, List<Map<String, dynamic>>>{};
  bool _keys = false;
  ImportMode _mode = ImportMode.merge;
  BackupCancellation? _cancel;
  BackupProgress _progress = const BackupProgress(
    phase: BackupPhase.checking,
    fraction: 0,
  );
  List<BackupDestinationChange>? _changes;
  final _approved = <String>{};
  Completer<Set<String>>? _consent;
  ImportResult? _result;
  final _clock = Stopwatch()..start();
  int _lastUpdate = 0;

  @override
  void initState() {
    super.initState();
    _inspect();
  }

  @override
  void dispose() {
    _cancelOperation();
    // An unlock or restore still reading the derived key clears it when it
    // ends (REG-239).
    if (!_unlocking && !_running) _keyCache.clear();
    _pass.dispose();
    if (_ownsCopy) unawaited(deleteIncomingCopy(_path));
    // A backup shared to Buddy is answered once its page closes (owner,
    // 2026-11-29, SHARE-KILLED B).
    answerIncomingFile(widget.filePath);
    super.dispose();
  }

  void _cancelOperation() {
    _cancel?.cancel();
    final consent = _consent;
    if (consent != null && !consent.isCompleted) {
      consent.completeError(const BackupCancelled());
    }
  }

  Future<void> _inspect() async {
    try {
      final file = File(_path);
      final size = await file.length();
      if (mounted) setState(() => _fileBytes = size);
      if (!await BackupV3.matches(file)) throw const BackupFormatException();
    } catch (e) {
      if (mounted) {
        setState(() {
          _retryable = e is FileSystemException;
          _error = _message(e);
        });
      }
    }
  }

  String _message(Object e) {
    final l10n = AppLocalizations.of(context);
    return switch (e) {
      BackupNewerVersionException() => l10n.backupImportNewerVersion,
      BackupFormatException() => l10n.backupImportUnsupportedFormat,
      BackupCorruptException() => l10n.backupImportCorrupt,
      _ => l10n.backupImportFailed,
    };
  }

  bool _retryable = false;

  Future<void> _retryRead() async {
    setState(() => _error = null);
    if (_header == null) await _inspect();
  }

  Future<void> _chooseAnother({bool fromFileCard = false}) async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _pickFromFileCard = fromFileCard;
      _typedWhilePicking = false;
    });
    // The line shows where the pick started. Under the error card's buttons
    // it is the page's last row: if it isn't wholly in view, the page scrolls
    // to its end so it shows above the navigation bar (owner, 2026-11-13,
    // REG-250.5). In the file card the page scrolls the least that brings it
    // wholly into view (REG-249.14). A line already in view stays where it
    // is.
    if (fromFileCard || _error != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revealBusyLine(toEnd: !fromFileCard),
      );
    }
    final started = _started;
    final l10n = AppLocalizations.of(context);
    final PickedBackup? picked;
    try {
      picked = await pickBackupFile(
        l10n,
        settings: ref.read(settingsRepoProvider),
      );
    } on PlatformException catch (error, stack) {
      if (mounted) {
        Report.errorFrom(
          ref,
          'backup',
          l10n.backupImportFailed,
          error: error,
          stack: stack,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (picked == null) return;
    final (:path, :copy) = picked;
    // A copy that lands after the page closed, or after an unlock or a
    // restore started, is dropped: the page keeps the file it works on, and
    // the key that work still reads stays as it is (REG-239).
    if (!mounted || _started != started || _unlocking || _running) {
      if (copy) unawaited(deleteIncomingCopy(path));
      return;
    }
    if (_ownsCopy) unawaited(deleteIncomingCopy(_path));
    // Choosing another file answers a backup shared to Buddy, so Android
    // ending Buddy after this brings nothing old back (owner, 2026-11-30,
    // SHARED-BACKUP-CHANGE A).
    answerIncomingFile(widget.filePath);
    _keyCache.clear();
    setState(() {
      _path = path;
      _ownsCopy = copy;
      _fileBytes = null;
      _header = null;
      _error = null;
      _wrong = false;
      _keys = false;
      // A passphrase typed before the pick was for the old file.
      if (!_typedWhilePicking) _pass.clear();
    });
    await _inspect();
  }

  void _revealBusyLine({required bool toEnd}) {
    final line = (toEnd ? _errorBusyLine : _fileBusyLine).currentContext;
    if (line == null) return;
    final scrollable = Scrollable.of(line);
    final viewport = scrollable.context.findRenderObject()! as RenderBox;
    final row = line.findRenderObject()! as RenderBox;
    final top = viewport.localToGlobal(Offset.zero).dy;
    final bottom =
        top + viewport.size.height - MediaQuery.paddingOf(line).bottom;
    final rowTop = row.localToGlobal(Offset.zero).dy;
    final rowBottom = rowTop + row.size.height;
    if (rowTop >= top && rowBottom <= bottom) return;
    final position = scrollable.position;
    final target = toEnd
        ? position.maxScrollExtent
        : (position.pixels + (rowTop < top ? rowTop - top : rowBottom - bottom))
              .clamp(position.minScrollExtent, position.maxScrollExtent);
    unawaited(
      position.animateTo(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
      ),
    );
  }

  Future<void> _unlock() async {
    _started++;
    setState(() {
      _unlocking = true;
      _wrong = false;
      _error = null;
    });
    try {
      final header = await BackupV3.preview(
        File(_path),
        _pass.text,
        keyCache: _keyCache,
      );
      final version = header['exportVersion'];
      if (version is int && version > ConfigService.exportVersion) {
        throw const BackupNewerVersionException();
      }
      if (version != ConfigService.exportVersion) {
        throw const BackupFormatException();
      }
      if (mounted) {
        setState(() {
          _header = header;
          _cachePreview(header);
          _scopes = _scopeSizes.keys.toSet();
        });
      }
    } on WrongPassphrase {
      _keyCache.clear();
      if (mounted) setState(() => _wrong = true);
    } catch (e, s) {
      AppLog.error('backup', 'unlock failed', e, s);
      if (mounted) {
        setState(() {
          _retryable =
              e is! BackupNewerVersionException &&
              e is! BackupFormatException &&
              e is! BackupCorruptException;
          _error = _message(e);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _unlocking = false);
      } else {
        _keyCache.clear();
      }
    }
  }

  void _cachePreview(Map<String, dynamic> header) {
    _scopeSizes.clear();
    _histories.clear();
    for (final chunk
        in (header['index'] as List).cast<Map<String, dynamic>>()) {
      final scope = chunk['scope'] as String;
      _scopeSizes[scope] = (_scopeSizes[scope] ?? 0) + (chunk['size'] as int);
    }
    for (final entry
        in (header['entries'] as List).cast<Map<String, dynamic>>()) {
      _histories.putIfAbsent(entry['kind'] as String, () => []).add(entry);
    }
  }

  List<Map<String, dynamic>> _entries(String kind) =>
      _histories[kind] ?? const [];
  int _scopeBytes(String scope) => _scopeSizes[scope] ?? 0;

  int get _selectedBytes =>
      _scopes.fold<int>(0, (sum, scope) => sum + _scopeBytes(scope));
  bool get _hasKeys =>
      (_header?['secretCount'] as int? ?? 0) > 0 &&
      _scopeSizes.containsKey('providers');

  Future<void> _pick(String kind, String title) async {
    final entries = _entries(kind);
    final result = await showBackupHistoryPicker(
      context,
      title: title,
      entries: entries,
      selected: entries
          .where((e) => _scopes.contains('$kind:${e['id']}'))
          .map((e) => e['id'] as String)
          .toSet(),
      textOnly: const {},
      allowTextOnly: false,
    );
    if (result != null && mounted) {
      setState(() {
        _scopes.removeWhere((s) => s.startsWith('$kind:'));
        _scopes.addAll(result.ids.map((id) => '$kind:$id'));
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

  Future<void> _restore() async {
    final l10n = AppLocalizations.of(context);
    if (_mode == ImportMode.replace &&
        !await confirmDestructive(
          context,
          title: l10n.backupReplaceConfirm,
          body: l10n.backupReplaceDescription,
          actionLabel: l10n.backupImportReplace,
        )) {
      return;
    }
    if (!mounted) return;
    // Held from staging through destination consent to the commit, so no
    // backup and no other writer overlaps it.
    await ActivityRegistry.instance.runExclusive(
      Activity.restore,
      () => _import(l10n),
    );
  }

  Future<void> _import(AppLocalizations l10n) async {
    _started++;
    setState(() {
      _running = true;
      _error = null;
    });
    _cancel = BackupCancellation();
    final restart = AppRestartScope.capture(context);
    try {
      final result = await ref
          .read(configServiceProvider)
          .importBackup(
            File(_path),
            _pass.text,
            ref.read(appDatabaseProvider),
            mode: _mode,
            restoreSecrets: _keys && _scopes.contains('providers'),
            scopes: {..._scopes},
            keyCache: _keyCache,
            cancellation: _cancel,
            onProgress: _onProgress,
            copyTitle: (title, kind) => mergeCopyTitle(l10n, title, kind),
            resolveDestinations: (changes) async {
              if (!mounted) throw const BackupCancelled();
              if (changes.isEmpty) return <String>{};
              // Destination details are authenticated staged records, not header data.
              // Keep the service suspended before its write transaction while reviewed.
              final consent = Completer<Set<String>>();
              setState(() {
                _approved.clear();
                _changes = changes;
                _consent = consent;
              });
              final approved = await consent.future;
              if (mounted) {
                setState(() {
                  _changes = null;
                  _consent = null;
                });
              }
              return approved;
            },
            resolveSkillConflicts: (conflicts) async {
              if (!mounted) throw const BackupCancelled();
              final choice = await askSkillConflicts(context, conflicts);
              if (choice == null) throw const BackupCancelled();
              return choice;
            },
          );
      // Restored: a backup shared to Buddy is answered now, not at Done's
      // restart, so Android ending Buddy meanwhile doesn't bring it back
      // (owner, 2026-11-29, SHARE-KILLED B).
      answerIncomingFile(widget.filePath);
      if (!mounted) {
        // Commit can win a cancellation race; stale scopes must still be reset.
        restart();
        return;
      }
      setState(() => _result = result);
      _keyCache.clear();
      _pass.clear();
    } on BackupCancelled {
      if (mounted) {
        setState(() {
          _changes = null;
          _consent = null;
        });
      }
    } catch (e, s) {
      AppLog.error('backup', 'restore failed', e, s);
      if (mounted) {
        setState(() {
          _retryable =
              e is! BackupNewerVersionException &&
              e is! BackupFormatException &&
              e is! BackupCorruptException;
          _error = _message(e);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _running = false);
      } else {
        _keyCache.clear();
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ActivityRegistry.instance,
    builder: (context, _) => _buildPage(context),
  );

  Widget _fileCard(AppLocalizations l10n) => SettingsCard(
    child: Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final action = TextButton(
            onPressed: _unlocking || _picking || _changes != null
                ? null
                : () => _chooseAnother(fromFileCard: true),
            child: Text(l10n.backupChangeFile),
          );
          final narrow = constraints.maxWidth < 420;
          final file = Row(
            children: [
              const BackupIconBadge(icon: AppIcons.backupArchive, small: true),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.basename(_path),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    if (_fileBytes != null)
                      Text(
                        backupSize(_fileBytes!),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (DateTime.tryParse(_header?['created'] as String? ?? '')
                        case final created?)
                      Text(
                        l10n.backupCreatedAt(backupDate(context, created)),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    // Where the pick was started: here for Change file…,
                    // under the error card's buttons for its own; one line
                    // on the page (REG-249.2, REG-249.14).
                    if (_picking && (_error == null || _pickFromFileCard)) ...[
                      const SizedBox(height: AppSpacing.xs),
                      BackupBusyLine(
                        key: _fileBusyLine,
                        text: l10n.backupOpeningFile,
                      ),
                    ],
                  ],
                ),
              ),
              if (!narrow) ...[const SizedBox(width: AppSpacing.sm), action],
            ],
          );
          return narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    file,
                    Align(alignment: Alignment.centerRight, child: action),
                  ],
                )
              : file;
        },
      ),
    ),
  );

  Widget _historyRow(BackupKind kind, String title) {
    final l10n = AppLocalizations.of(context);
    final key = kind.name;
    final entries = _entries(key);
    final selected = entries
        .where((e) => _scopes.contains('$key:${e['id']}'))
        .toList();
    final bytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e['bytes'] as int? ?? 0),
    );
    return BackupHistoryScopeRow(
      title: title,
      summary: selected.isEmpty
          ? l10n.backupHistoryNone(entries.length)
          : l10n.backupHistoryCount(
              selected.length,
              entries.length,
              backupSize(bytes),
            ),
      empty: entries.isEmpty,
      value: selected.isEmpty
          ? false
          : selected.length == entries.length
          ? true
          : null,
      onChoose: () => _pick(key, title),
      onToggle: () => setState(() {
        if (selected.length == entries.length) {
          _scopes.removeWhere((s) => s.startsWith('$key:'));
        } else {
          _scopes.addAll(entries.map((e) => '$key:${e['id']}'));
        }
      }),
    );
  }

  Widget _destinations(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DestinationReviewHeading(changes: _changes!),
      const SizedBox(height: AppSpacing.lg),
      SettingsSectionLabel(label: l10n.backupNeedsOk),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: StackedRows(
          // Rows stacked as boxes under full-width dividers (owner, 2026-11-20).
          child: Column(
            children: [
              for (var i = 0; i < _changes!.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                DestinationConsentTile(
                  key: ValueKey(_changes![i].token),
                  change: _changes![i],
                  approved: _approved.contains(_changes![i].token),
                  onChanged: (value) => setState(
                    () => value
                        ? _approved.add(_changes![i].token)
                        : _approved.remove(_changes![i].token),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ],
  );

  Widget _restoreSelection(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionLabel(label: l10n.backupRestoreInclude),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: StackedRows(
          // Rows stacked as boxes under full-width dividers (owner, 2026-11-20),
          // each 72 px or more, its highlight filling it (owner, 2026-11-27,
          // SET51.17-SCOPE B).
          child: Column(
            children: [
              for (final scope in [BackupKind.settings, BackupKind.providers])
                if (_scopeSizes.containsKey(scope.name)) ...[
                  if (scope == BackupKind.providers &&
                      _scopeSizes.containsKey('settings'))
                    const Divider(height: 1),
                  FilledMinCheckRow(
                    tile: CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        scope == BackupKind.settings
                            ? l10n.backupAppSettings
                            : l10n.backupProviders,
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(backupSize(_scopeBytes(scope.name))),
                          if (scope == BackupKind.settings)
                            Text(l10n.backupAppSettingsDesc),
                          if (scope == BackupKind.providers && _keys)
                            Text(
                              l10n.backupProvidersRequired,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                            ),
                        ],
                      ),
                      value: _scopes.contains(scope.name),
                      onChanged: scope == BackupKind.providers && _keys
                          ? null
                          : (value) => setState(
                              () => value == true
                                  ? _scopes.add(scope.name)
                                  : _scopes.remove(scope.name),
                            ),
                    ),
                  ),
                ],
              if (_hasKeys) ...[
                if (_scopeSizes.containsKey('settings') ||
                    _scopeSizes.containsKey('providers'))
                  const Divider(height: 1),
                FilledMinCheckRow(
                  tile: CheckboxListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(l10n.backupSecrets),
                    subtitle: BackupNotice(
                      text: l10n.backupRestoreSecretsBody,
                      warning: _keys,
                    ),
                    value: _keys,
                    onChanged: (value) => setState(() {
                      _keys = value == true;
                      if (_keys) _scopes.add(BackupKind.providers.name);
                    }),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      if (_histories.values.any((entries) => entries.isNotEmpty)) ...[
        // The page's 24 px above every section label (REG-247.3).
        const SizedBox(height: AppSpacing.lg),
        SettingsSectionLabel(label: l10n.backupHistorySection),
        const SizedBox(height: AppSpacing.sm),
        SettingsCard(
          child: Column(
            children: [
              for (final (kind, title) in [
                (BackupKind.chat, l10n.backupChatHistory),
                (BackupKind.drawing, l10n.backupDrawHistory),
                (BackupKind.call, l10n.backupCallHistory),
              ])
                if (_entries(kind.name).isNotEmpty) ...[
                  if (kind == BackupKind.drawing &&
                          _entries('chat').isNotEmpty ||
                      kind == BackupKind.call &&
                          (_entries('chat').isNotEmpty ||
                              _entries('drawing').isNotEmpty))
                    const Divider(height: 1),
                  _historyRow(kind, title),
                ],
            ],
          ),
        ),
      ],
    ],
  );

  Widget _restoreMode(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionLabel(label: l10n.backupHow),
      const SizedBox(height: AppSpacing.sm),
      ChoiceCard(
        selected: _mode == ImportMode.merge,
        onTap: () => setState(() => _mode = ImportMode.merge),
        title: l10n.backupImportMerge,
        subtitle: l10n.backupMergeDescription,
      ),
      const SizedBox(height: AppSpacing.sm),
      ChoiceCard(
        selected: _mode == ImportMode.replace,
        onTap: () => setState(() => _mode = ImportMode.replace),
        title: l10n.backupImportReplace,
        subtitle: l10n.backupReplaceDescription,
        child: _mode == ImportMode.replace
            ? BackupNotice(text: l10n.backupReplaceWarningBadge)
            : null,
      ),
    ],
  );

  Widget _unlockCard(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsSectionLabel(label: l10n.backupUnlock),
      const SizedBox(height: AppSpacing.sm),
      SettingsCard(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.backupUnlockHint,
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
                  enabled: !_unlocking,
                  onChanged: (_) => setState(() {
                    _wrong = false;
                    if (_picking) _typedWhilePicking = true;
                  }),
                  onSubmitted: (_) {
                    if (_pass.text.isNotEmpty && !_unlocking && !_picking) {
                      _unlock();
                    }
                  },
                  decoration: backupPassphraseDecoration(
                    labelText: l10n.backupPassphraseLabel,
                    labelGrowth: backupPassphraseLabelGrowth(
                      context,
                      l10n.backupPassphraseLabel,
                      constraints.maxWidth,
                    ),
                    errorText: _wrong ? l10n.backupWrongPassphrase : null,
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
              const SizedBox(height: AppSpacing.md),
              LayoutBuilder(
                builder: (context, constraints) {
                  final action = FilledButton(
                    onPressed: _unlocking || _picking || _pass.text.isEmpty
                        ? null
                        : _unlock,
                    // Where the spinner and the label don't fit side by side
                    // (a small phone at large text), the label takes its own
                    // line under the spinner rather than overflowing; the
                    // padding keeps the spinner off the button's edge there.
                    child: _unlocking
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.xs,
                            ),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.xs,
                              children: [
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                Text(
                                  l10n.backupUnlocking,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          )
                        : Text(l10n.backupUnlock),
                  );
                  return MediaQuery.sizeOf(context).width < 420
                      ? SizedBox(width: double.infinity, child: action)
                      : Align(alignment: Alignment.centerRight, child: action);
                },
              ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _buildPage(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final result = _result;
    final Widget content;
    Widget? bottom;
    String? notice;
    if (_running && _consent == null) {
      content = BackupWorkingView(
        progress: _progress,
        contentBytes: _selectedBytes,
        onCancel: _cancelOperation,
      );
    } else if (result != null) {
      content = BackupRestoreResultView(
        result: result,
        settingsRestored: _scopes.contains(BackupKind.settings.name),
        hadKeys: _hasKeys,
        onRestart: () => AppRestartScope.restart(context),
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _fileCard(l10n),
          const SizedBox(height: AppSpacing.lg),
          if (_error != null)
            BackupDoneView(
              title: l10n.backupRestoreFailedTitle,
              details: _error!,
              error: true,
              actions: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.backupImportCancel),
                ),
                if (_retryable) ...[
                  OutlinedButton(
                    onPressed: _picking ? null : _chooseAnother,
                    // Centred lines once it wraps (owner, 2026-11-11,
                    // XC-47).
                    child: Text(
                      l10n.backupChooseAnother,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  FilledButton(
                    onPressed: _picking ? null : _retryRead,
                    child: Text(l10n.backupTryAgain),
                  ),
                ] else
                  FilledButton(
                    onPressed: _picking ? null : _chooseAnother,
                    child: Text(
                      l10n.backupChooseAnother,
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
              busy: _picking && !_pickFromFileCard
                  ? BackupBusyLine(
                      key: _errorBusyLine,
                      text: l10n.backupOpeningFile,
                      centered: true,
                    )
                  : null,
            )
          else if (_header == null)
            _unlockCard(l10n)
          else if (_changes != null)
            _destinations(l10n)
          else
            BackupTwoColumns(
              left: _restoreSelection(l10n),
              right: _restoreMode(l10n),
            ),
        ],
      );
      if (_header != null && _error == null) {
        if (_changes != null) {
          bottom = BackupBottomBar(
            summary: l10n.backupConsentSummary(
              _approved.length,
              _changes!.length,
            ),
            supporting: l10n.backupConsentUntickedHint,
            actions: [
              OutlinedButton(
                onPressed: _cancelOperation,
                child: Text(l10n.backupImportCancel),
              ),
              FilledButton(
                onPressed: () {
                  final consent = _consent;
                  if (consent != null && !consent.isCompleted) {
                    consent.complete({..._approved});
                  }
                },
                child: Text(
                  l10n.backupDestinationContinue,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          );
        } else {
          final busy = backupBusyMessage(
            l10n,
            ActivityRegistry.instance.blockingBackup,
          );
          // An opened backup reaches this page while other work runs, so the
          // reason Restore is unavailable stands out at the page's top.
          notice = busy;
          bottom = BackupBottomBar(
            summary: l10n.backupSelectionTotal(backupSize(_selectedBytes)),
            supporting: l10n.backupReloadAfterwards,
            actions: [
              FilledButton(
                onPressed: _scopes.isEmpty || busy != null || _picking
                    ? null
                    : _restore,
                child: Text(
                  _mode == ImportMode.replace
                      ? l10n.backupRestoreReplaceAction
                      : l10n.backupRestoreAction,
                ),
              ),
            ],
          );
        }
      }
    }
    // Restored repositories are stale until restart; don't navigate back into them.
    return BackupFlowScaffold(
      title: l10n.backupRestoreSection,
      canLeave: result == null,
      running: _running,
      onCancel: _cancelOperation,
      bottom: bottom,
      notice: notice,
      child: content,
    );
  }
}

class BackupRestoreResultView extends StatelessWidget {
  const BackupRestoreResultView({
    super.key,
    required this.result,
    required this.onRestart,
    this.settingsRestored = false,
    this.hadKeys = false,
  });
  final ImportResult result;
  final VoidCallback onRestart;
  final bool settingsRestored;
  final bool hadKeys;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final chats =
        result.sessionsNew + result.sessionsUpdated + result.sessionsForked;
    final settingsValues = [
      if (settingsRestored) l10n.backupResultRestored,
      if (result.agents > 0) l10n.backupRestoredAgents(result.agents),
      if (result.skills > 0) l10n.backupRestoredSkills(result.skills),
      if (result.savedWords > 0) l10n.backupRestoredWords(result.savedWords),
    ];
    // Each agent or skill left out, its name cut at the character too
    // complex to display safely, a line of its own under the summary
    // (owner, 2026-11-19, too-complex characters: reject just those items).
    final notRestored = [
      for (final r in result.notRestored)
        l10n.backupNotRestoredTooComplex(
          drawableName(r.name),
          switch (r.field) {
            'name' => l10n.agentName,
            'description' => l10n.agentDescription,
            'avatar' => l10n.agentAvatar,
            _ => l10n.agentSectionInstructions,
          },
        ),
      // Each search engine whose Endpoint override the backup had on, kept
      // switched off because the HTTPS rule refuses its text (owner,
      // 2026-11-30, DATA-66 A).
      for (final (:engine, :reason) in result.searchOverridesOff)
        switch (reason) {
          EndpointSecurityReason.insecureTransport =>
            l10n.backupResultOverrideOffHttps(
              SearchConfigRepo.engineLabel(engine),
            ),
          EndpointSecurityReason.embeddedCredentials =>
            l10n.backupResultOverrideOffCredentials(
              SearchConfigRepo.engineLabel(engine),
            ),
        },
    ];
    final providerValues = [
      if (result.providers > 0) l10n.backupRestoredProviders(result.providers),
      if (result.models > 0) l10n.backupRestoredModels(result.models),
      if (result.tags > 0) l10n.backupRestoredTags(result.tags),
      if (result.mcpServers > 0)
        l10n.mcpBackupRestoredServers(result.mcpServers),
    ];
    final rows = <Widget>[
      if (settingsValues.isNotEmpty)
        BackupSummaryRow(
          label: l10n.backupAppSettings,
          value: settingsValues.join('\n'),
        ),
      if (providerValues.isNotEmpty)
        BackupSummaryRow(
          label: l10n.backupProviders,
          value: providerValues.join('\n'),
        ),
      if (chats > 0)
        BackupSummaryRow(
          label: l10n.backupChatHistory,
          value: l10n.backupRestoredChats(chats),
        ),
      if (result.drawings > 0)
        BackupSummaryRow(
          label: l10n.backupDrawHistory,
          value: l10n.backupRestoredDrawings(result.drawings),
        ),
      if (result.callSessions > 0)
        BackupSummaryRow(
          label: l10n.backupCallHistory,
          value: l10n.backupRestoredCalls(result.callSessions),
        ),
      // Keys the restore found already stored aren't skipped ones: like
      // every row here, the row names only what the restore changed.
      if (result.secrets > 0 || (hadKeys && result.secretsUnchanged == 0))
        BackupSummaryRow(
          label: l10n.backupSecrets,
          value: result.secrets > 0
              ? l10n.backupRestoredKeys(result.secrets)
              : l10n.backupResultKeysSkipped,
        ),
    ];
    final summary = [
      if (rows.isNotEmpty)
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: context.appSurfaceSecondary,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: context.appHairline),
          ),
          // Each row takes the card's width, so a row whose value goes
          // under its label starts at the card's edge, as the others do
          // (owner, 2026-11-18, REG-303.31 A).
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                rows[i],
              ],
            ],
          ),
        ),
      for (final line in notRestored) ...[
        const SizedBox(height: AppSpacing.sm),
        Text(line, style: Theme.of(context).textTheme.bodySmall),
      ],
      // Like every count above, only when there are some: "0 duplicate
      // conversations skipped" told nothing (found 2026-12-01 by the page
      // writer).
      if (result.sessionsSkipped > 0) ...[
        const SizedBox(height: AppSpacing.md),
        Text(
          l10n.backupSkipped(result.sessionsSkipped),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ];
    return BackupDoneView(
      title: l10n.backupRestored,
      details: '',
      subtitle: l10n.backupReloadDesc,
      // Nothing to report leaves no empty summary's gap above Done.
      summary: summary.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: summary,
            ),
      actions: [
        FilledButton(onPressed: onRestart, child: Text(l10n.backupDone)),
      ],
    );
  }
}
