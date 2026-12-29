import 'package:flutter/material.dart';

/// What the phone's Back button does on this screen. The app moves between
/// screens by replacing them, so without this Back would close the app from
/// anywhere. An open drawer is closed first; an open dialog closes itself.
///
/// The browser's Back button is not affected.
class BackTo extends StatelessWidget {
  const BackTo({super.key, required this.onBack, required this.child});

  /// Null leaves Back to the phone, which closes the app: right on a
  /// person's home screen and nowhere else.
  final VoidCallback? onBack;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: onBack == null,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) return;
      final scaffold = Scaffold.maybeOf(context);
      if (scaffold != null && scaffold.isDrawerOpen) {
        scaffold.closeDrawer();
      } else {
        onBack?.call();
      }
    },
    child: child,
  );
}
