import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../insights/insights_repository.dart';
import '../insights/insights_widgets.dart';
import '../shell/page_widgets.dart';

/// "Data Stores" for admins: whether each big-data store answers, what it
/// holds and the day's counters (docs/big-data.md). PostgreSQL stays the
/// system of record, so a store that is down shows here and nowhere else.
class DataStoresPage extends ConsumerWidget {
  const DataStoresPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(storeStatusProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageIntro(
          title: 'Data Stores',
          subtitle:
              'The six stores every finished session is copied to after '
              'PostgreSQL has saved it.',
          action: OutlinedButton.icon(
            key: const Key('stores-refresh'),
            onPressed: () => ref.invalidate(storeStatusProvider),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Check again'),
          ),
        ),
        AsyncSection(
          value: status,
          onRetry: () => ref.invalidate(storeStatusProvider),
          builder: (status) {
            if (status['enabled'] != true) {
              return const AppCard(
                child: InlineBanner(
                  key: Key('stores-off'),
                  tone: BannerTone.info,
                  message:
                      'The big-data stores are switched off on this server. '
                      'Set BIGDATA_ENABLED=true in backend/.env and start them '
                      'with docker-compose.bigdata.yml (docs/big-data.md).',
                ),
              );
            }
            final stores = [
              for (final s in status['stores'] as List) s as Json,
            ];
            final today = status['today'] as Json?;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (today != null) ...[
                  AppCard(
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 16,
                      children: [
                        for (final entry in today.entries)
                          Figure(readable(entry.key), shown(entry.value)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                for (final store in stores)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _StoreCard(store: store),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _StoreCard extends StatelessWidget {
  const _StoreCard({required this.store});

  final Json store;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final ok = store['ok'] == true;
    final detail = store['detail'] as Json?;
    return AppCard(
      key: Key('store-${store['store']}'),
      accent: ok ? AppColors.primaryMint : AppColors.severityRed,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${store['product']}', style: text.titleMedium),
              Pill.neutral('${store['kind']}'),
              ok
                  ? const Pill.success('Answering')
                  : Pill(
                      'Not answering',
                      foreground: AppColors.severityRed,
                      background: AppColors.severityRedBg,
                    ),
            ],
          ),
          if (detail != null && detail.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                for (final entry in detail.entries)
                  if (entry.value is! Map && entry.value is! List)
                    Figure(readable(entry.key), shown(entry.value)),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Writes since the API started: ${shown(store['writes'])}'
            '${store['last_write_at'] == null ? '' : '  ·  last at ${store['last_write_at']}'}',
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
          if (store['last_error'] != null) ...[
            const SizedBox(height: 8),
            InlineBanner(message: '${store['last_error']}'),
          ],
        ],
      ),
    );
  }
}
