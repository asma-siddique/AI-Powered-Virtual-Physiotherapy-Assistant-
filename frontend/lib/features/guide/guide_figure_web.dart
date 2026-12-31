import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';

/// assets/guide/figure.js, fetched the first time a guide is opened.
extension type _FigureModule._(JSObject _) implements JSObject {
  external _Figure createFigure(JSObject host, _FigureOptions options);
}

extension type _FigureOptions._(JSObject _) implements JSObject {
  external factory _FigureOptions({
    JSString exercise,
    JSFunction onReady,
    JSFunction onFailed,
  });
}

extension type _Figure._(JSObject _) implements JSObject {
  external void dispose();
}

class PlatformGuideFigure extends StatefulWidget {
  const PlatformGuideFigure({
    super.key,
    required this.exercise,
    required this.onReady,
    required this.onFailed,
  });

  final String exercise;
  final VoidCallback onReady;
  final ValueChanged<String> onFailed;

  @override
  State<PlatformGuideFigure> createState() => _PlatformGuideFigureState();
}

class _PlatformGuideFigureState extends State<PlatformGuideFigure> {
  _Figure? _figure;

  Future<void> _start(JSObject host) async {
    try {
      final address = Uri.base.resolve(
        ui_web.assetManager.getAssetUrl('assets/guide/figure.js'),
      );
      final module = await importModule('$address'.toJS).toDart;
      // The guide was closed while the figure was still being fetched.
      if (!mounted) return;
      _figure = (module as _FigureModule).createFigure(
        host,
        _FigureOptions(
          exercise: widget.exercise.toJS,
          onReady: (() {
            if (mounted) widget.onReady();
          }).toJS,
          onFailed: ((JSString reason) {
            if (mounted) widget.onFailed(reason.toDart);
          }).toJS,
        ),
      );
    } catch (error) {
      if (mounted) widget.onFailed('$error');
    }
  }

  @override
  void dispose() {
    _figure?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'div',
    onElementCreated: (element) => _start(element as JSObject),
  );
}
