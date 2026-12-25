/// Report under a Chat, Workshop or Call reply, a Draw image, a
/// Scribe result, Lookup's AI answer, Sentence of the day or Forms &
/// synonyms, or Call's pronunciation or grammar feedback: names the model and
/// provider that made it, links to that provider's own report channel when
/// Buddy knows one, and offers Hide. Nothing goes to Buddy's developer: asingingbird
/// neither creates nor receives what models return.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/support_launcher.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../models/model_display_name.dart';
import '../providers/providers_controller.dart';

/// What a report is about: a Chat or Workshop reply, a Call tutor
/// line ([callReply]: the reply dialog, whose Hide says the line leaves the
/// call rather than the chat), a Draw picture card, or a [result]: a Scribe
/// result, Lookup's AI answer, Sentence of the day or Forms & synonyms, or
/// Call's pronunciation or grammar feedback.
enum ReportedContent { reply, callReply, image, result }

/// Where a provider takes reports of what its models return, by the host of
/// its API base URL.
///
/// Only channels the provider's own pages name for reporting harmful,
/// unlawful or policy-breaking content are listed; every other provider gets
/// the "doesn't know" line. Pages read on 2026-11-06:
/// - OpenAI: help.openai.com/en/articles/10245791 (content reporting webform)
/// - Anthropic: support.claude.com/en/articles/7996906 (content in Claude
///   outputs → content reporting form)
/// - Mistral AI: help.mistral.ai/en/articles/347635 and mistral.ai/report
/// - xAI: x.ai/legal/acceptable-use-policy ("Report a violation")
/// - DeepSeek: cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html
///   (complaints and reports of violations)
/// - Groq: console.groq.com/docs/legal/ai-policy (Trust & Safety email)
/// - Moonshot AI (China platform): platform.moonshot.cn/docs/agreement/modeluse
///   (投诉举报途径)
/// - Zhipu BigModel: docs.bigmodel.cn/cn/guide/platform/securityaudit
///   (违法及不良内容反馈; WeCom and phone only, so the link opens that page)
/// - Cohere: docs.cohere.com/docs/usage-policy (violations, including Outputs)
const _reportChannels = <String, String>{
  'api.openai.com': 'https://openai.com/form/report-content/',
  'api.anthropic.com': 'https://claude.com/form/anthropic-content-reporting',
  'api.mistral.ai': 'https://mistral.ai/report',
  'api.x.ai': 'mailto:support@x.ai',
  'api.deepseek.com': 'mailto:api-service@deepseek.com',
  'api.groq.com': 'mailto:AIsafety@groq.com',
  'api.moonshot.cn': 'mailto:support@moonshot.cn',
  'open.bigmodel.cn':
      'https://docs.bigmodel.cn/cn/guide/platform/securityaudit',
  'api.cohere.com': 'mailto:safety@cohere.com',
  'api.cohere.ai': 'mailto:safety@cohere.com',
};

/// The report channel of [provider], or null when Buddy doesn't know one.
Uri? providerReportChannel(ent.Provider provider) {
  final base = provider.baseUrl.trim().isEmpty
      ? defaultBaseUrlFor(provider.kind)
      : provider.baseUrl.trim();
  final host = Uri.tryParse(base)?.host.toLowerCase();
  final channel = _reportChannels[host];
  return channel == null ? null : Uri.parse(channel);
}

/// Shows the Report dialog for [content] that [modelRef] made. True when the
/// user chose Hide.
Future<bool> showContentReportDialog(
  BuildContext context, {
  required ReportedContent content,
  required String? modelRef,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => ContentReportDialog(content: content, modelRef: modelRef),
    ) ??
    false;

/// Who made a reply, image or result, where its provider takes reports, and
/// Hide.
class ContentReportDialog extends ConsumerWidget {
  const ContentReportDialog({
    super.key,
    required this.content,
    required this.modelRef,
  });

  final ReportedContent content;

  /// `providerId/modelId` of the model that made it; null for content saved
  /// before it recorded its model.
  final String? modelRef;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final model = ref.watch(modelDisplayNameProvider(modelRef));
    final slash = modelRef?.indexOf('/') ?? -1;
    final providerId = slash > 0 ? modelRef!.substring(0, slash) : null;
    final provider = ref
        .watch(providersControllerProvider)
        .asData
        ?.value
        .providers
        .where((p) => p.id == providerId)
        .firstOrNull;
    final channel = provider == null ? null : providerReportChannel(provider);
    return AlertDialog(
      title: Text(switch (content) {
        ReportedContent.reply ||
        ReportedContent.callReply => l10n.reportReplyTitle,
        ReportedContent.image => l10n.reportImageTitle,
        ReportedContent.result => l10n.reportResultTitle,
      }),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_body(l10n, model: model, provider: provider?.name)),
            // A removed provider, or none recorded, leaves nothing to report
            // to or look up.
            if (provider != null) ...[
              const SizedBox(height: AppSpacing.md),
              if (channel != null)
                TextButton.icon(
                  onPressed: () => _open(context, channel),
                  icon: const Icon(AppIcons.externalLink),
                  label: Text(l10n.reportToProvider(provider.name)),
                )
              else
                Text(l10n.reportNoKnownChannel(provider.name)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(switch (content) {
            ReportedContent.reply ||
            ReportedContent.callReply => l10n.reportHideReply,
            ReportedContent.image => l10n.reportHideImage,
            ReportedContent.result => l10n.reportHideResult,
          }),
        ),
      ],
    );
  }

  /// Who made it: the model and the provider by name or, once the provider or
  /// only the model is gone, a sentence of its own saying which. A reply or
  /// result saved before it recorded its model says Buddy didn't record it
  /// (REG-234.5); a Draw image always stores its model, and Call offers no
  /// Report on a line without one, so those two have no such sentence.
  String _body(
    AppLocalizations l10n, {
    required String? model,
    required String? provider,
  }) => switch (content) {
    ReportedContent.reply =>
      modelRef == null
          ? l10n.reportReplyBodyNoModel
          : provider == null
          ? l10n.reportReplyBodyRemovedProvider
          : model == null
          ? l10n.reportReplyBodyRemovedModel(provider)
          : l10n.reportReplyBody(model, provider),
    ReportedContent.callReply =>
      provider == null
          ? l10n.reportCallReplyBodyRemovedProvider
          : model == null
          ? l10n.reportCallReplyBodyRemovedModel(provider)
          : l10n.reportCallReplyBody(model, provider),
    ReportedContent.image =>
      provider == null
          ? l10n.reportImageBodyRemovedProvider
          : model == null
          ? l10n.reportImageBodyRemovedModel(provider)
          : l10n.reportImageBody(model, provider),
    ReportedContent.result =>
      modelRef == null
          ? l10n.reportResultBodyNoModel
          : provider == null
          ? l10n.reportResultBodyRemovedProvider
          : model == null
          ? l10n.reportResultBodyRemovedModel(provider)
          : l10n.reportResultBody(model, provider),
  };

  /// Opens the provider's form in the browser, or its address in the mail
  /// app. The dialog stays open, so the user can still hide the content. When
  /// nothing opens it, a form gets About's sentence, and an address is named,
  /// so the report can still go from any mail account (the error stays in
  /// Notifications).
  static Future<void> _open(BuildContext context, Uri channel) async {
    final l10n = AppLocalizations.of(context);
    final mail = channel.isScheme('mailto');
    if (await launchSupportUri(channel) || !context.mounted) return;
    Report.errorContext(
      context,
      'report',
      mail
          ? l10n.reportEmailAppMissing(channel.path)
          : l10n.supportLaunchFailed,
    );
  }
}

/// Stands in for a reply, picture card or result the user hid: says so, with
/// Show.
class HiddenContentLine extends StatelessWidget {
  const HiddenContentLine({
    super.key,
    required this.content,
    required this.onShow,
    this.onCard = false,
  });

  final ReportedContent content;
  final VoidCallback onShow;

  /// On a tool card (Scribe's, Saved words' or Lookup's AI answer), Show takes
  /// `appAccentText`, as Scribe's Add instructions does: the accent fill reads
  /// 4.31:1 on the light grey cards and 3.82:1 on Lookup's dark one.
  final bool onCard;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final color = context.appSecondaryText;
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: color);
    // The icon and the text's first line share the centre of Show's 48 px
    // target however far the text wraps. A line taller than the target makes
    // Show's own label line as tall, so both then start at the top.
    final line = textLineHeight(context, style);
    final inset = line < kMinInteractiveDimension
        ? (kMinInteractiveDimension - line) / 2
        : 0.0;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(top: inset),
            child: FirstLineIcon(
              AppIcons.hiddenContent,
              style: style,
              size: 18,
              color: color,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Padding(
              padding: EdgeInsets.only(top: inset),
              child: Text(switch (content) {
                ReportedContent.reply ||
                ReportedContent.callReply => l10n.reportHiddenReply,
                ReportedContent.image => l10n.reportHiddenImage,
                ReportedContent.result => l10n.reportHiddenResult,
              }, style: style),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          TextButton(
            onPressed: onShow,
            style: onCard
                ? TextButton.styleFrom(foregroundColor: context.appAccentText)
                : null,
            child: Text(l10n.actionShow),
          ),
        ],
      ),
    );
  }
}
