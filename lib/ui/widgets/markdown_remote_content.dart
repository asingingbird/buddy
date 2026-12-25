import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_localizations.dart';
import '../../services/mcp/mcp_images.dart' show mcpMaxImagePixels;
import '../../services/notification/report.dart';
import '../../services/web/web_fetcher.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_text_context_menu.dart';

Future<void> openMarkdownLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return;
  if (uri.scheme != 'https' && uri.scheme != 'mailto') {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.chatLinkConfirmTitle),
        content: SelectableText(url, contextMenuBuilder: appTextContextMenu),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.chatLinkOpen),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
  }
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Launchers can throw platform errors as well as return false.
  }
  if (!opened && context.mounted) {
    // The sentences the rest of the app says when no app opens a link:
    // About's, or for an email link Report's, which names the address so
    // the user can write to it from any mail account (owner, 2026-11-28,
    // XC-72.4 A; REG-233.14 B, APP-32.6 A).
    final l10n = AppLocalizations.of(context);
    final address = uri.isScheme('mailto') ? uri.path : '';
    Report.errorContext(
      context,
      'markdown',
      address.isEmpty
          ? l10n.supportLaunchFailed
          : l10n.reportEmailAppMissing(address),
    );
  }
}

/// A web picture in a reply: a chip that loads it on a tap (CHAT-01), then
/// the picture. One that fails to load (an error from the site, no answer, a
/// refused address, not a picture, over [mcpMaxImagePixels]) comes back as
/// a chip with the broken-picture icon the other viewers use, "Couldn't load
/// image: chart (host)", whose tap fetches it again; with no alt text the
/// chips name only the site (owner, 2026-11-25, CHAT-54.5 A).
class MarkdownRemoteImage extends StatefulWidget {
  const MarkdownRemoteImage({super.key, required this.url, required this.alt});
  final String url;
  final String alt;
  @override
  State<MarkdownRemoteImage> createState() => _MarkdownRemoteImageState();
}

class _MarkdownRemoteImageState extends State<MarkdownRemoteImage> {
  String? _approved;
  Future<({Uint8List bytes, int width})>? _picture;

  void _load() => setState(() {
    _approved = widget.url;
    final picture = WebFetcher().fetchImage(widget.url).then(_withinPixelCap);
    // Listened to from the start: a failure that comes before the
    // FutureBuilder subscribes is not an unhandled error.
    picture.ignore();
    _picture = picture;
  });

  /// The chip: Load image before a tap, Couldn't load image after a
  /// [failed] one; either loads the picture.
  Widget _chip(BuildContext context, {required bool failed}) {
    final l10n = AppLocalizations.of(context);
    final host = Uri.tryParse(widget.url)?.host ?? widget.url;
    final alt = widget.alt.trim();
    return ActionChip(
      avatar: failed
          ? const Icon(AppIcons.pictureMissing)
          : const Icon(Icons.image_outlined),
      label: Text(switch ((failed, alt.isEmpty)) {
        (false, false) => l10n.chatRemoteImageLoad(alt, host),
        (false, true) => l10n.chatRemoteImageLoadNoAlt(host),
        (true, false) => l10n.chatRemoteImageFailed(alt, host),
        (true, true) => l10n.chatRemoteImageFailedNoAlt(host),
      }),
      onPressed: _load,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_approved == widget.url) {
      return FutureBuilder<({Uint8List bytes, int width})>(
        future: _picture,
        builder: (context, snapshot) {
          if (snapshot.hasError) return _chip(context, failed: true);
          final picture = snapshot.data;
          if (picture == null) return const CircularProgressIndicator();
          // Reuse decoded pictures within 256 physical-pixel width steps.
          // Only decode width is bounded; layout still fits the reply's width.
          // A picture narrower than its step decodes at its own width, which
          // every wider step would decode it at too: one decode, not one per
          // step (IMP-50).
          final ratio = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 8.0);
          final requested = (MediaQuery.sizeOf(context).width * ratio).ceil();
          final width = math.min(
            ((requested + 255) ~/ 256) * 256,
            picture.width,
          );
          // The other thumbnails' 10 px corners (owner, 2026-11-15, R8 A).
          return ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Image(
              image: ResizeImage(
                MemoryImage(picture.bytes),
                width: width < 1 ? 1 : width,
                policy: ResizeImagePolicy.fit,
              ),
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) =>
                  _chip(context, failed: true),
            ),
          );
        },
      );
    }
    return _chip(context, failed: false);
  }
}

/// [bytes], with the width the engine's own codec gives them reading only the
/// header, when the picture is within REG-260's [mcpMaxImagePixels];
/// otherwise it throws, and the image shows its failure chip as an
/// undecodable one does (CHAT-54.5 A). The engine decodes a PNG whole
/// before scaling it, so a 260 KB one claiming 16384² would take 1 GiB
/// (CHAT-43). Any format the codec reads
/// (ICO, AVIF and HEIC too, which the header parser doesn't) is measured the
/// same way.
Future<({Uint8List bytes, int width})> _withinPixelCap(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    descriptor.dispose();
    // Each side before the product, as mcpImageFits does (UNC-331).
    if (width <= 0 ||
        height <= 0 ||
        width > mcpMaxImagePixels ||
        height > mcpMaxImagePixels ||
        width * height > mcpMaxImagePixels) {
      throw StateError('Picture too large to decode: ${width}x$height');
    }
    return (bytes: bytes, width: width);
  } finally {
    buffer.dispose();
  }
}
