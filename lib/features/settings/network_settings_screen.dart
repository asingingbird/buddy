import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../l10n/app_localizations.dart';
import '../../services/network/proxy_settings.dart';
import '../../services/network/proxy_settings_store.dart';
import '../../services/network/proxy_tunnel.dart';
import '../../services/notification/report.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_switch.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/guarded_back_swipe.dart';
import '../../ui/widgets/menu_picker_field.dart';
import '../../ui/widgets/top_bar.dart';
import '../agents/editor_back.dart';
import '../providers/provider_test_button.dart';
import 'widgets/settings_section.dart';

/// Settings › Network: the user's proxy (owner, 2026-11-26). Off by default;
/// on, every connection Buddy makes goes through it, and one that can't
/// reach it fails rather than going around it (`NetworkProxy`).
///
/// The switch takes effect at once, saving the fields with it; edited fields
/// are saved with Save, and Test proxy checks them as typed, unsaved. Leaving
/// with edits unsaved asks first.
class NetworkSettingsScreen extends ConsumerStatefulWidget {
  const NetworkSettingsScreen({super.key});

  static const route = '/settings/network';

  @override
  ConsumerState<NetworkSettingsScreen> createState() =>
      _NetworkSettingsScreenState();
}

class _NetworkSettingsScreenState extends ConsumerState<NetworkSettingsScreen> {
  final _host = TextEditingController();
  final _port = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _bypass = TextEditingController();
  var _kind = ProxyKind.http;

  /// What is saved; null until loaded.
  ProxySettings? _saved;

  /// Field errors show once a save, a switch-on or a test found some, then
  /// follow the typing.
  var _showErrors = false;
  var _saving = false;
  var _testing = false;

  /// The running Test proxy: its Stop, an edit and leaving the page end its
  /// request through the proxy, not only its spinner (SET-54 line 7).
  final _testOperation = OperationOwner<TunnelAttempt>(
    cancel: (cancel) => cancel.cancel(),
  );
  bool? _testOk;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    for (final c in [_host, _port, _username, _password, _bypass]) {
      c.addListener(_edited);
    }
    // The notification centre's link to Call goes back through this page
    // as Back does, asking first (REG-320 A).
    EditorBack.add(this, _back);
  }

  @override
  void dispose() {
    EditorBack.remove(this);
    _testOperation.supersede();
    for (final c in [_host, _port, _username, _password, _bypass]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Set while [_load] fills the fields, during a build: not an edit.
  var _loading = false;

  void _load(ProxySettings saved) {
    _loading = true;
    _saved = saved;
    _kind = saved.kind;
    _host.text = saved.host;
    _port.text = saved.port?.toString() ?? '';
    _username.text = saved.username;
    _password.text = saved.password;
    _bypass.text = saved.bypass;
    _seen = _fields;
    _loading = false;
  }

  /// The type and the fields' texts, as [_edited] last saw them.
  Object? _seen;

  Object get _fields => (
    _kind,
    _host.text,
    _port.text,
    _username.text,
    _password.text,
    _bypass.text,
  );

  /// Any edit: a test result no longer describes the fields. A controller
  /// also tells of a tap that only moves the cursor or the selection, and
  /// the same type can be picked again: neither is an edit.
  void _edited() {
    if (_loading || !mounted) return;
    final fields = _fields;
    if (fields == _seen) return;
    _seen = fields;
    _testOperation.supersede();
    setState(() {
      _testing = false;
      _testOk = null;
      _testMessage = null;
    });
  }

  /// The fields as typed, under the saved switch.
  ProxySettings get _draft {
    final portText = _port.text.trim();
    return ProxySettings(
      enabled: _saved?.enabled ?? false,
      kind: _kind,
      host: normalizeProxyHost(_host.text),
      // A port that isn't a number reads as out of range, not as missing.
      port: portText.isEmpty ? null : int.tryParse(portText) ?? -1,
      username: _username.text,
      password: _username.text.isEmpty ? '' : _password.text,
      bypass: _bypass.text.trim(),
    );
  }

  /// What [draft] can't be saved with. Only credentials typed here are held
  /// to an HTTP proxy's password rule (owner, 2026-11-27, CH-9 B): a stored
  /// password (saved before the page refused such passwords, restored from
  /// a backup made then, or one the key store couldn't read at launch,
  /// which loads empty) keeps working when another field is saved.
  Set<ProxyFieldError> _errorsOf(ProxySettings draft) {
    final saved = _saved;
    final typed =
        saved == null ||
        saved.kind != draft.kind ||
        saved.username != draft.username ||
        saved.password != draft.password;
    return draft.validate(password: typed);
  }

  bool get _dirty {
    final saved = _saved;
    return saved != null && _draft != saved;
  }

  Future<void> _save(ProxySettings next) async {
    setState(() => _saving = true);
    try {
      await ref.read(proxySettingsProvider.notifier).save(next);
      if (!mounted) return;
      setState(() {
        _saved = next;
        _showErrors = false;
      });
    } on Object catch (e, s) {
      AppLog.error('network', 'proxy settings save failed', e, s);
      if (mounted) {
        Report.errorContext(
          context,
          'network',
          AppLocalizations.of(context).networkProxySaveFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// On saves the fields with it, once they are valid; off keeps them.
  Future<void> _setEnabled(bool on) async {
    final saved = _saved;
    if (saved == null) return;
    if (!on) return _save(saved.copyWith(enabled: false));
    final draft = _draft.copyWith(enabled: true);
    if (_errorsOf(draft).isNotEmpty) {
      setState(() => _showErrors = true);
      return;
    }
    await _save(draft);
  }

  Future<void> _saveFields() async {
    final draft = _draft;
    if (_errorsOf(draft).isNotEmpty) {
      setState(() => _showErrors = true);
      return;
    }
    await _save(draft);
  }

  Future<void> _test() async {
    final draft = _draft;
    if (_errorsOf(draft).isNotEmpty) {
      setState(() => _showErrors = true);
      return;
    }
    final ticket = _testOperation.supersede();
    final cancel = TunnelAttempt();
    _testOperation.attach(ticket, cancel);
    setState(() {
      _testing = true;
      _testOk = null;
      _testMessage = null;
    });
    final l10n = AppLocalizations.of(context);
    final test = ref.read(proxyTesterProvider);
    String message;
    bool ok;
    try {
      final took = await test(draft, cancel);
      ok = true;
      message = l10n.networkProxyTestOk(took.inMilliseconds);
    } on Object catch (e) {
      ok = false;
      message = switch (proxyFailureOf(e)) {
        (:final kind, :final address) => proxyProblemText(l10n, kind, address),
        // The proxy reached the site; its certificate, as it came back,
        // isn't trusted here (owner, 2026-11-28, SET-54.8 A).
        null when e is ProxyUntrustedCertificateException =>
          l10n.networkProxyTestUntrustedCertificate,
        null => l10n.networkProxyTestFailed,
      };
      if (!cancel.isCancelled) AppLog.warn('network', 'proxy test failed: $e');
    } finally {
      _testOperation.release(ticket);
    }
    if (!mounted || ticket.isStale) return;
    setState(() {
      _testing = false;
      _testOk = ok;
      _testMessage = message;
    });
  }

  void _stopTest() {
    _testOperation.supersede();
    setState(() => _testing = false);
  }

  /// Back: leaves at once with nothing unsaved, else asks first; true once
  /// the page closed itself, false when it stays.
  Future<bool> _back() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return true;
    }
    return _confirmLeave();
  }

  /// "Discard your changes?": true once Discard closed the page, false when
  /// the user keeps editing or the page went meanwhile.
  Future<bool> _confirmLeave() async {
    final l10n = AppLocalizations.of(context);
    final route = ModalRoute.of(context);
    final discard = await confirmDestructive(
      context,
      title: l10n.networkDiscardTitle,
      body: l10n.networkDiscardBody,
      actionLabel: l10n.networkDiscard,
      cancelLabel: l10n.actionKeepEditing,
    );
    if (!discard || !mounted || route?.isActive == false) return false;
    Navigator.of(context).pop();
    return true;
  }

  /// Port's width beside Host.
  static const _portWidth = 120.0;

  /// The lines Host's error may take.
  static const _hostErrorLines = 3;

  /// An outlined field's text inset on each side: its content padding (12)
  /// and the border's gap padding (4).
  static const _fieldTextInset = 16.0;

  /// Whether Host, beside Port in a row [width] wide, holds its hint on one
  /// line and its longest error in [_hostErrorLines], measured as the
  /// fields draw them (as BesideOrBelow measures).
  bool _hostFitsBeside(
    BuildContext context,
    AppLocalizations l10n,
    double width,
  ) {
    final theme = Theme.of(context);
    final room = width - _portWidth - AppSpacing.sm - 2 * _fieldTextInset;
    bool fits(String text, TextStyle? style, int lines) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        maxLines: lines,
      )..layout(maxWidth: room);
      final cut = painter.didExceedMaxLines;
      painter.dispose();
      return !cut;
    }

    final error = theme.textTheme.bodySmall;
    return room > 0 &&
        fits(l10n.networkProxyHostHint, theme.textTheme.bodyLarge, 1) &&
        fits(l10n.networkProxyHostInvalid, error, _hostErrorLines) &&
        fits(l10n.networkProxyHostMissing, error, _hostErrorLines);
  }

  String? _errorFor(
    AppLocalizations l10n,
    Set<ProxyFieldError> errors,
    List<ProxyFieldError> mine,
  ) {
    if (!_showErrors) return null;
    for (final error in mine) {
      if (!errors.contains(error)) continue;
      return switch (error) {
        ProxyFieldError.hostMissing => l10n.networkProxyHostMissing,
        ProxyFieldError.hostInvalid => l10n.networkProxyHostInvalid,
        ProxyFieldError.portMissing => l10n.networkProxyPortMissing,
        ProxyFieldError.portInvalid => l10n.networkProxyPortInvalid,
        ProxyFieldError.credentialsInvalid => switch (_kind) {
          ProxyKind.http => l10n.networkProxyUsernameColon,
          ProxyKind.socks5 => l10n.networkProxyCredentialsTooLong,
        },
        ProxyFieldError.passwordInvalid => l10n.networkProxyPasswordInvalid,
        // The text as [_draft] holds it: the list [_errorsOf] read is reused.
        ProxyFieldError.bypassInvalid => l10n.networkProxyBypassInvalid(
          ProxyBypass.of(_bypass.text.trim()).invalid.first,
        ),
      };
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final loaded = ref.watch(proxySettingsProvider);
    if (_saved == null) {
      if (loaded.asData?.value case final saved?) _load(saved);
    }
    final saved = _saved;
    final appBar = AppBar(
      centerTitle: true,
      leading: const TopBarBackButton(),
      leadingWidth: topBarLeadingWidth(1),
      title: Text(l10n.settingsNetwork),
    );
    if (saved == null) {
      return Scaffold(
        appBar: appBar,
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final help = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    final draft = _draft;
    final errors = _errorsOf(draft);
    final dirty = _dirty;
    const always = FloatingLabelBehavior.always;
    final credentialsError = _errorFor(l10n, errors, const [
      ProxyFieldError.credentialsInvalid,
    ]);
    // The back button, system Back and the back swipe all come here; on iOS,
    // where PopScope turns the page's swipe off, through GuardedBackSwipe.
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: GuardedBackSwipe(
        enabled: dirty,
        onSwipe: _confirmLeave,
        child: Scaffold(
          appBar: appBar,
          // Clear of a side system bar or cutout, as the top bar (XC-51), and
          // its end above the navigation bar (AGT-40.2).
          body: SafeArea(
            top: false,
            bottom: false,
            child: ListView(
              padding: withSystemBarBelow(
                context,
                const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md,
                ),
              ),
              children: [
                SettingsInfoBanner(text: l10n.networkBanner),
                const SizedBox(height: AppSpacing.lg),
                SettingsSectionLabel(label: l10n.networkProxySection),
                const SizedBox(height: AppSpacing.sm),
                SettingsCard(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ExcludeSemantics(
                                    child: Text(
                                      l10n.networkProxyUse,
                                      style: theme.textTheme.bodyLarge,
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.xs),
                                  Text(
                                    saved.enabled
                                        ? l10n.networkProxyOnStatus(
                                            saved.address,
                                          )
                                        : l10n.networkProxyOffStatus,
                                    style: help,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            AppSwitch(
                              value: saved.enabled,
                              label: l10n.networkProxyUse,
                              onChanged: _saving ? null : _setEnabled,
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        MenuPickerField<ProxyKind>.field(
                          label: l10n.networkProxyType,
                          value: _kind,
                          items: ProxyKind.values,
                          itemLabel: (kind) => switch (kind) {
                            ProxyKind.http => l10n.networkProxyTypeHttp,
                            ProxyKind.socks5 => l10n.networkProxyTypeSocks5,
                          },
                          onChanged: (kind) {
                            setState(() => _kind = kind);
                            _edited();
                          },
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        LayoutBuilder(
                          builder: (context, box) {
                            final host = TextField(
                              controller: _host,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              decoration: InputDecoration(
                                labelText: l10n.networkProxyHost,
                                hintText: l10n.networkProxyHostHint,
                                floatingLabelBehavior: always,
                                errorText: _errorFor(l10n, errors, const [
                                  ProxyFieldError.hostMissing,
                                  ProxyFieldError.hostInvalid,
                                ]),
                                errorMaxLines: _hostErrorLines,
                              ),
                              contextMenuBuilder: appTextContextMenu,
                            );
                            final port = TextField(
                              controller: _port,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(5),
                              ],
                              decoration: InputDecoration(
                                labelText: l10n.networkProxyPort,
                                floatingLabelBehavior: always,
                                errorText: _errorFor(l10n, errors, const [
                                  ProxyFieldError.portMissing,
                                  ProxyFieldError.portInvalid,
                                ]),
                                errorMaxLines: 3,
                              ),
                              contextMenuBuilder: appTextContextMenu,
                            );
                            // Port under Host where Host beside it would cut
                            // its hint or its longest error; side by side
                            // where both fit, as on a 390 px phone (owner,
                            // 2026-11-27, SET-51.5 A).
                            if (!_hostFitsBeside(context, l10n, box.maxWidth)) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  host,
                                  const SizedBox(height: AppSpacing.sm),
                                  port,
                                ],
                              );
                            }
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: host),
                                const SizedBox(width: AppSpacing.sm),
                                // Room for "Enter the port." / 请输入端口。 on
                                // one line where it can be.
                                SizedBox(width: _portWidth, child: port),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        TextField(
                          controller: _username,
                          autocorrect: false,
                          decoration: InputDecoration(
                            labelText: l10n.networkProxyUsername,
                            floatingLabelBehavior: always,
                            errorText: _kind == ProxyKind.http
                                ? credentialsError
                                : null,
                            errorMaxLines: 3,
                          ),
                          contextMenuBuilder: appTextContextMenu,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        TextField(
                          controller: _password,
                          obscureText: true,
                          enabled: _username.text.isNotEmpty,
                          decoration: InputDecoration(
                            labelText: l10n.networkProxyPassword,
                            floatingLabelBehavior: always,
                            errorText: _kind == ProxyKind.socks5
                                ? credentialsError
                                : _errorFor(l10n, errors, const [
                                    ProxyFieldError.passwordInvalid,
                                  ]),
                            errorMaxLines: 3,
                          ),
                          contextMenuBuilder: appTextContextMenu,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        TextField(
                          controller: _bypass,
                          autocorrect: false,
                          keyboardType: TextInputType.multiline,
                          minLines: 2,
                          maxLines: 6,
                          decoration: InputDecoration(
                            labelText: l10n.networkProxyBypass,
                            floatingLabelBehavior: always,
                            errorText: _errorFor(l10n, errors, const [
                              ProxyFieldError.bypassInvalid,
                            ]),
                            errorMaxLines: 3,
                          ),
                          contextMenuBuilder: appTextContextMenu,
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(l10n.networkProxyBypassHelp, style: help),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                // Test at the start, Save at the end; Test's label wraps
                // before it pushes Save off the row.
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: ConnectionTestAction(
                        busy: _testing,
                        label: l10n.networkProxyTest,
                        onTest: _test,
                        onStop: _stopTest,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      onPressed: dirty && !_saving ? _saveFields : null,
                      child: Text(l10n.actionSave),
                    ),
                  ],
                ),
                // Nothing reserved: the help right under the buttons, a
                // result between them with all its lines (owner,
                // 2026-11-27, SET-51.18 A).
                Semantics(
                  liveRegion: true,
                  child: ConnectionTestResult(
                    ok: _testOk,
                    message: _testMessage,
                    reserve: false,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(l10n.networkProxyTestHelp, style: help),
                const SizedBox(height: AppSpacing.lg),
                SettingsInfoBanner(text: l10n.networkProxyNotThrough),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
