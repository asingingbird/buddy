import 'package:material_ui/material_ui.dart';

import '../../core/remote_endpoint.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../tokens.dart';
import 'app_text_context_menu.dart';
import 'error_presenter.dart';

/// The connection fields every provider dialog shows — language models and
/// cloud speech, adding and editing alike — in one order and one wording:
/// Display name, Base URL, API Key.
///
/// A new kind of provider gets them by using this widget, so the dialogs
/// cannot drift apart again. A kind or vendor picker goes ABOVE these fields:
/// it decides the default address the Base URL hint shows.
///
/// Labels always float above their fields, so an empty field still shows its
/// placeholder: the default address in Base URL, and in API Key either the
/// saved key's masked preview (in normal text, since a key IS set) or a grey
/// "Not set". The user can tell at a glance what is configured.
class ProviderConnectionFields extends StatelessWidget {
  const ProviderConnectionFields({
    super.key,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    this.savedKeyPreview,
    this.onToggleKeyRemoval,
    this.keyRemoved = false,
    this.nameHint,
    this.baseUrlHint,
    this.baseUrlHelper,
    this.autofocus = false,
    this.onChanged,
  });

  final TextEditingController name;
  final TextEditingController baseUrl;
  final TextEditingController apiKey;

  /// The stored key's masked preview when editing; null or empty when no key
  /// is saved. Typing replaces the key; leaving the field blank keeps it.
  final String? savedKeyPreview;

  /// Edit provider of a provider that holds a saved key and works without
  /// one: shows Remove key (Keep key once [keyRemoved]) under the key field.
  /// Null shows no button. The caller keeps [keyRemoved] and deletes the key
  /// only on Save (owner, 2026-11-30, REMOVE-KEY A).
  final VoidCallback? onToggleKeyRemoval;

  /// The saved key is marked for removal: the field reads "Not set".
  final bool keyRemoved;

  final String? nameHint;

  /// Usually the provider's default address, shown (not filled in) so a blank
  /// field visibly means "use the default".
  final String? baseUrlHint;
  final String? baseUrlHelper;

  /// Focuses Display name when the dialog opens.
  final bool autofocus;

  /// Called after any edit, for dialogs whose submit button depends on them.
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final changed = onChanged == null ? null : (String _) => onChanged!();
    final preview = keyRemoved ? '' : savedKeyPreview ?? '';
    const always = FloatingLabelBehavior.always;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: name,
          autofocus: autofocus,
          decoration: InputDecoration(
            labelText: l10n.providerName,
            hintText: nameHint,
            floatingLabelBehavior: always,
          ),
          onChanged: changed,
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: baseUrl,
          decoration: InputDecoration(
            labelText: l10n.providerBaseUrl,
            hintText: baseUrlHint,
            helperText: baseUrlHelper,
            floatingLabelBehavior: always,
          ),
          onChanged: changed,
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: apiKey,
          obscureText: true,
          decoration: InputDecoration(
            labelText: l10n.providerApiKey,
            hintText: preview.isEmpty ? l10n.providerKeyNotSet : preview,
            hintStyle: preview.isEmpty
                ? null
                : theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
            floatingLabelBehavior: always,
          ),
          onChanged: changed,
          contextMenuBuilder: appTextContextMenu,
        ),
        if (onToggleKeyRemoval != null)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: onToggleKeyRemoval,
              child: Text(
                keyRemoved ? l10n.providerKeyKeep : l10n.providerKeyRemove,
              ),
            ),
          ),
      ],
    );
  }
}

/// Keep provider drafts open on a credential-policy refusal. Syntax remains
/// unrestricted, and Test stays enabled for every draft. [withKey] is
/// whether the provider will have an API key: the one typed, or a saved one.
void submitProviderEndpoint(
  BuildContext context,
  String endpoint, {
  required bool withKey,
}) {
  try {
    requireSafeRemoteEndpoint(endpoint, withKey: withKey);
    Navigator.pop(context, true);
  } on EndpointSecurityException catch (error) {
    final notice = describeErrorNotice(
      AppLocalizations.of(context),
      error,
      context: ErrorContext.tool,
    );
    Report.errorContext(
      context,
      'provider',
      notice.message,
      summary: notice.summary,
    );
  }
}
