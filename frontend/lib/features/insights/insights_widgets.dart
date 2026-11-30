import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import 'insights_repository.dart';

/// A card holding one answer from one big-data store. While the stores are
/// switched off or down it says so instead of showing an error, because
/// nothing about the patient is wrong.
class InsightCard extends StatelessWidget {
  const InsightCard({
    super.key,
    required this.title,
    required this.store,
    required this.value,
    required this.onRetry,
    required this.builder,
  });

  final String title;

  /// Which store answers, shown small beside the title ("Neo4j").
  final String store;
  final AsyncValue<Object?> value;
  final VoidCallback onRetry;
  final Widget Function(BuildContext context) builder;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: text.titleMedium)),
              Pill.neutral(store),
            ],
          ),
          const SizedBox(height: 12),
          value.when(
            skipLoadingOnRefresh: true,
            loading: () => const LinearProgressIndicator(),
            error: (error, _) => _Unavailable(error: error, onRetry: onRetry),
            data: (_) => builder(context),
          ),
        ],
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final off =
        error is ApiException &&
        (error as ApiException).code == 'bigdata_disabled';
    final missing =
        error is ApiException && (error as ApiException).code == 'not_found';
    final message = off
        ? 'Big-data insights are switched off on this server '
              '(BIGDATA_ENABLED). Everything else works as usual.'
        : missing
        ? (error as ApiException).message
        : isStoreUnavailable(error)
        ? (error as ApiException).message
        : 'This could not be loaded.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InlineBanner(
          key: Key(off ? 'insight-off' : 'insight-unavailable'),
          tone: off || missing ? BannerTone.info : BannerTone.warning,
          message: message,
        ),
        if (!off) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Try again'),
          ),
        ],
      ],
    );
  }
}

/// A label and a figure, side by side.
class Figure extends StatelessWidget {
  const Figure(this.label, this.value, {super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: text.titleLarge),
          Text(
            label,
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}

/// "—" for nothing, else the value as written.
String shown(Object? value, {String suffix = ''}) =>
    value == null ? '—' : '$value$suffix';

/// "knee_valgus" as "Knee valgus".
String readable(Object? key) {
  final words = '${key ?? ''}'.replaceAll('_', ' ').trim();
  return words.isEmpty ? '—' : words[0].toUpperCase() + words.substring(1);
}
