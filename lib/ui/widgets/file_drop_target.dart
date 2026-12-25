import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../app_icons.dart';
import '../file_type_groups.dart';
import '../tokens.dart';

/// A [FileDropTarget.imagesOnly] owner with refusals of its own (Draw's
/// format and reference limit) takes the drop here instead of
/// [FileDropTarget.onFiles], so one drop raises one warning: it gets every
/// drop, even one with no image left, with whether unsupported files or
/// folders were [ignored], and the drop-images-only warning becomes its to give.
typedef ImageDropCallback =
    Future<void> Function(List<XFile> images, {required bool ignored});

/// A drop region's job: the owner's ingest and its error report, for a widget
/// (such as [ComposerShell]) that places the [FileDropTarget] itself so the
/// highlight matches its own box.
@immutable
class FileDropHandler {
  const FileDropHandler({
    required this.hint,
    this.onFiles,
    this.onImages,
    required this.onError,
    this.enabled = true,
    this.imagesOnly = false,
  }) : assert((onFiles == null) != (onImages == null)),
       assert(onImages == null || imagesOnly);

  final String hint;
  final Future<void> Function(List<XFile>)? onFiles;
  final ImageDropCallback? onImages;
  final void Function(Object, StackTrace) onError;
  final bool enabled;
  final bool imagesOnly;
}

/// Whether this platform takes OS file drops. The vendored desktop_drop has no
/// Android or iOS implementation, so both keep only their ordinary pickers.
bool get platformOffersFileDrops =>
    kIsWeb ||
    (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android);

/// Whether OS drags may reach a drop region at [context] now: the platform
/// takes drops, the region's branch is not paused, and it is the uncovered top
/// surface of every enclosing navigator, with no dialog, drawer or menu over
/// it. [FileDropTarget] and [FileDragObserver] share this one rule.
bool offersFileDrops(BuildContext context) =>
    platformOffersFileDrops &&
    _ownsInput(context) &&
    TickerMode.valuesOf(context).enabled;

bool _ownsInput(BuildContext context) {
  // ModalRoute.of(parentNavigator.context) subscribes that navigator, not
  // this region. Subscribe here to the enclosing route models too, so a
  // root dialog rebuilds the drop region in a retained branch. A null aspect
  // listens to every change, including route-local drawer/menu history.
  context.visitAncestorElements((element) {
    if (element is InheritedElement && element.widget is InheritedModel) {
      context.dependOnInheritedElement(element);
    }
    return true;
  });
  var route = ModalRoute.of(context);
  while (route != null) {
    if (!route.isCurrent || route.willHandlePopInternally) return false;
    final parentContext = route.navigator?.context;
    route = parentContext == null ? null : ModalRoute.of(parentContext);
  }
  return true;
}

/// OS file ingress; the owner keeps its picker validation and error reporting.
class FileDropTarget extends StatefulWidget {
  const FileDropTarget({
    super.key,
    required this.child,
    required this.hint,
    this.onFiles,
    this.onImages,
    required this.onError,
    this.enabled = true,
    this.radius = AppRadius.md,
    this.inset = const EdgeInsets.all(AppSpacing.sm),
    this.imagesOnly = false,
    this.highlighted = false,
    this.onReceiving,
  }) : assert((onFiles == null) != (onImages == null)),
       assert(onImages == null || imagesOnly);

  final Widget child;

  /// What the zone says over its target while files are dragged over it;
  /// empty, its icon alone.
  final String hint;

  /// The dropped files that passed the filter; exactly one of this and
  /// [onImages] is set.
  final Future<void> Function(List<XFile>)? onFiles;
  final ImageDropCallback? onImages;
  final void Function(Object, StackTrace) onError;
  final bool enabled;
  final double radius;
  final EdgeInsets inset;
  final bool imagesOnly;

  /// A surrounding drag observer may reveal this input before it is hovered.
  /// It never expands this target's drop hit area.
  final bool highlighted;

  /// Told when a drop on this target starts to arrive, with a future that
  /// completes once it is in (handed over, refused or failed): Linux may
  /// resolve the files first, macOS opens their access, then the owner
  /// ingests them. An owner that lists this target only for a drag keeps it
  /// until then, as unmounting it would lose the drop.
  final ValueSetter<Future<void>>? onReceiving;

  @override
  State<FileDropTarget> createState() => FileDropTargetState();
}

class FileDropTargetState extends State<FileDropTarget> {
  bool _hovering = false;
  Future<void>? _receiving;

  /// The latest drop's arrival, as [FileDropTarget.onReceiving] gets it (null
  /// before the first drop): a test that drops files waits for the owner's
  /// ingest to finish, as no frame or spinner says when it has.
  @visibleForTesting
  Future<void>? get receiving => _receiving;

  Future<void> _receive(List<DropItem> items) async {
    final accessed = <DropItem>[];
    try {
      final files = <XFile>[];
      var unsupported = false;
      for (final item in items) {
        if (!mounted) return;
        if (item is DropItemDirectory ||
            (widget.imagesOnly &&
                !FileTypeGroups.acceptsName(
                  FileTypeGroups.images,
                  item.name,
                ))) {
          if (widget.imagesOnly) {
            unsupported = true;
          } else {
            widget.onError(
              const FormatException('Unsupported file'),
              StackTrace.current,
            );
          }
          continue;
        }
        if (item.extraAppleBookmark?.isNotEmpty ?? false) {
          if (await DesktopDrop.instance.startAccessingSecurityScopedResource(
            bookmark: item.extraAppleBookmark!,
          )) {
            accessed.add(item);
          }
        }
        files.add(item);
      }
      if (!mounted) return;
      final onImages = widget.onImages;
      if (onImages != null) {
        if (files.isNotEmpty || unsupported) {
          await onImages(files, ignored: unsupported);
        }
        return;
      }
      if (unsupported) {
        Report.info(
          'drop',
          AppLocalizations.of(context).fileDropImagesOnlyWarning,
          context: context,
          warning: true,
        );
      }
      if (files.isNotEmpty) await widget.onFiles!(files);
    } catch (error, stack) {
      if (mounted) widget.onError(error, stack);
    } finally {
      for (final item in accessed.reversed) {
        try {
          await DesktopDrop.instance.stopAccessingSecurityScopedResource(
            bookmark: item.extraAppleBookmark!,
          );
        } catch (error, stack) {
          if (mounted) widget.onError(error, stack);
        }
      }
    }
  }

  bool _contains(Offset position) {
    final box = context.findRenderObject();
    return box is RenderBox && (Offset.zero & box.size).contains(position);
  }

  @override
  Widget build(BuildContext context) {
    if (!platformOffersFileDrops) return widget.child;
    final enabled = widget.enabled && offersFileDrops(context);
    final scheme = Theme.of(context).colorScheme;
    return DropTarget(
      enable: enabled,
      onDragEntered: (details) =>
          setState(() => _hovering = _contains(details.localPosition)),
      onDragUpdated: (details) =>
          setState(() => _hovering = _contains(details.localPosition)),
      onDragExited: (_) => setState(() => _hovering = false),
      onDropPending: (details) {
        if (enabled && _contains(details.localPosition)) {
          widget.onReceiving?.call(details.done);
        }
      },
      onDragDone: (details) {
        setState(() => _hovering = false);
        if (enabled && _contains(details.localPosition)) {
          final received = _receiving = _receive(details.files);
          widget.onReceiving?.call(received);
          unawaited(received);
        }
      },
      child: Stack(
        children: [
          widget.child,
          if (enabled && (_hovering || widget.highlighted))
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: widget.inset,
                  // A near-opaque zone over the target, so the hint never
                  // collides with the controls underneath it.
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        scheme.primary.withValues(alpha: 0.08),
                        scheme.surface,
                      ).withValues(alpha: 0.94),
                      border: Border.all(color: scheme.primary, width: 2),
                      borderRadius: BorderRadius.circular(widget.radius),
                    ),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.fileDrop, color: scheme.primary),
                            // An empty hint draws the icon alone, as on a
                            // lost reference's 56 px tile in Draw.
                            if (widget.hint.isNotEmpty) ...[
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(
                                child: Text(
                                  widget.hint,
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context).textTheme.titleSmall
                                      ?.copyWith(color: scheme.onSurface),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Tells its owner when OS files are dragged over [child], by the same rule
/// as the drop zones themselves ([offersFileDrops]), so the owner can bring
/// its [FileDropTarget] into view. It accepts nothing: only a drop zone does.
class FileDragObserver extends StatelessWidget {
  const FileDragObserver({
    super.key,
    required this.child,
    required this.onEntered,
    required this.onEnded,
    this.enabled = true,
  });

  final Widget child;

  /// Files are dragged over [child].
  final VoidCallback onEntered;

  /// The drag left [child], was dropped, or [child] stopped offering drops
  /// (a dialog or menu opened over it).
  final VoidCallback onEnded;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!platformOffersFileDrops) return child;
    return DropTarget(
      enable: enabled && offersFileDrops(context),
      onDragEntered: (_) => onEntered(),
      onDragExited: (_) => onEnded(),
      onDragDone: (_) => onEnded(),
      child: child,
    );
  }
}
