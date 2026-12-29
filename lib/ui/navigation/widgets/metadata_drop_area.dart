import 'dart:typed_data';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:nai_casrand/core/constants/image_formats.dart';
import 'package:nai_casrand/data/services/image_service.dart';
import 'package:nai_casrand/ui/core/utils/flushbar.dart';
import 'package:nai_casrand/ui/core/utils/generation_lock.dart';
import 'package:nai_casrand/ui/core/utils/platform_support.dart';
import 'package:nai_casrand/ui/navigation/view_models/metadata_drop_area_viewmodel.dart';
import 'package:nai_casrand/ui/navigation/widgets/image_import_dialog.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

class MetadataDropArea extends StatefulWidget {
  final MetadataDropAreaViewmodel viewmodel;
  final WidgetBuilder childBuilder;

  MetadataDropArea({
    super.key,
    MetadataDropAreaViewmodel? viewmodel,
    required this.childBuilder,
  }) : viewmodel = viewmodel ?? MetadataDropAreaViewmodel();

  @override
  State<MetadataDropArea> createState() => _MetadataDropAreaState();
}

class _MetadataDropAreaState extends State<MetadataDropArea> {
  bool _isDragging = false;

  @override
  Widget build(BuildContext context) {
    if (!supportsSuperNativeExtensions) {
      return widget.childBuilder(context);
    }

    final routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final enabled = routeCurrent && TickerMode.valuesOf(context).enabled;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.viewmodel,
        generationBusyListenable(),
      ]),
      builder: (context, _) {
        final locked = isGenerationBusy();
        final dropEnabled = enabled && !locked;
        return DropRegion(
          formats: Formats.standardFormats,
          onDropOver: (_) =>
              dropEnabled ? DropOperation.copy : DropOperation.none,
          onDropEnter: (_) {
            if (!dropEnabled || _isDragging) return;
            setState(() {
              _isDragging = true;
            });
          },
          onDropLeave: (_) {
            if (!_isDragging) return;
            setState(() {
              _isDragging = false;
            });
          },
          onPerformDrop: (event) async {
            if (!enabled) return;
            if (isGenerationBusy()) {
              if (_isDragging) {
                setState(() {
                  _isDragging = false;
                });
              }
              showGenerationLockedError(context);
              return;
            }
            await _handleDropEvent(context, event);
          },
          child: Stack(
            // 使用 Stack 来叠加遮罩层
            children: [
              widget.childBuilder(context),
              getMask(context),
            ],
          ),
        );
      },
    );
  }

  Widget getMask(context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _isDragging ? 0.8 : 0.0, // 半透明度
          duration: const Duration(milliseconds: 500),
          child: Container(
            color: Theme.of(context).disabledColor,
            child: Center(
              child: Text(
                tr('drop_to_import_image'), // 提示文字
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyMedium!.color, // 文字颜色
                  fontSize: 20.0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleDropEvent(
    BuildContext context,
    PerformDropEvent event,
  ) async {
    setState(() {
      _isDragging = false; // 拖拽结束后移除遮罩
    });
    try {
      final item = event.session.items.first;
      final reader = item.dataReader;
      if (reader == null) throw Exception('Could not get reader.');
      reader.getFile(imageFormat, (file) async {
        try {
          final bytes = Uint8List.fromList(await file.readAll());
          final fileName = file.fileName ?? 'Imported image';
          final candidate = ImageImportCandidate(
            bytes: bytes,
            fileName: fileName,
          );
          if (!context.mounted) return;
          if (isGenerationBusy()) {
            showGenerationLockedError(context);
            return;
          }
          await showImageImportDialog(
            context,
            candidate: candidate,
            viewmodel: widget.viewmodel,
            metadataLoader: () => ImageImportCandidate.fromImageBytes(
              bytes: bytes,
              fileName: fileName,
              extractMetadata:
                  ImageService().extractMetadataFromBytesInBackground,
            ),
          );
        } catch (error) {
          if (!context.mounted) return;
          showErrorBar(
            context,
            tr('image_import_action_failed'),
          );
        }
      });
    } catch (e) {
      if (!context.mounted) return;
      showErrorBar(context,
          '${tr('import_metadata_from_image')}${tr('failed')}${tr('colon')}$e');
    }
  }
}
