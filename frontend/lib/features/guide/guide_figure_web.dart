import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';

import 'guide_figure.dart';

/// assets/guide/figure.js, fetched the first time a guide is opened.
extension type _FigureModule._(JSObject _) implements JSObject {
  external _Figure createFigure(JSObject host, _FigureOptions options);
}

extension type _FigureOptions._(JSObject _) implements JSObject {
  external factory _FigureOptions({
    JSString exercise,
    JSAny? scene,
    JSFunction onReady,
    JSFunction onRound,
    JSFunction onFailed,
  });
}

extension type _Figure._(JSObject _) implements JSObject {
  external void show(JSAny? scene);
  external void play(JSBoolean on);
  external void dispose();
}

@JS('JSON.parse')
external JSAny? _parse(JSString json);

class PlatformGuideFigure extends StatefulWidget {
  const PlatformGuideFigure({super.key, required this.figure});

  final GuideFigure figure;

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
          exercise: widget.figure.exercise.toJS,
          scene: _parse(widget.figure.scene.toJson().toJS),
          onReady: ((JSBoolean moving) {
            if (mounted) widget.figure.onReady(moving.toDart);
          }).toJS,
          onRound: ((JSString id) {
            if (mounted) widget.figure.onRound(id.toDart);
          }).toJS,
          onFailed: ((JSString reason) {
            if (mounted) widget.figure.onFailed(reason.toDart);
          }).toJS,
        ),
      );
      if (!widget.figure.playing) _figure!.play(false.toJS);
    } catch (error) {
      if (mounted) widget.figure.onFailed('$error');
    }
  }

  @override
  void didUpdateWidget(PlatformGuideFigure old) {
    super.didUpdateWidget(old);
    final (now, before) = (widget.figure, old.figure);
    // Playing first: a figure that holds still shows a new scene's clearest
    // moment, a playing one starts it from the beginning.
    if (now.playing != before.playing) _figure?.play(now.playing.toJS);
    if (now.scene != before.scene) {
      _figure?.show(_parse(now.scene.toJson().toJS));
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
