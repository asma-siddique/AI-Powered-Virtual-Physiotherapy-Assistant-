import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import 'repetitions.dart';

/// One thing to work on after a session: a check that was flagged, the
/// server's own message for it, and on how many repetitions (SCRUM-284).
class Improvement {
  const Improvement({
    required this.check,
    required this.message,
    required this.repetitions,
    required this.worst,
  });

  final String check;

  /// What the server told the patient, word for word.
  final String message;

  /// On how many repetitions it was flagged.
  final int repetitions;

  /// The most serious it was on any of them.
  final FeedbackTier worst;

  /// "on 3 of 10 repetitions"
  String howOften(int total) => total == 1
      ? 'on your only repetition'
      : 'on $repetitions of $total repetitions';
}

/// The corrections that came up most often, from each repetition's
/// feedback: most frequent first, then the most serious, at most [limit].
/// Nothing is added or reworded: each is the server's message for a check
/// it flagged, counted once for each repetition it was flagged on.
List<Improvement> whatToImprove(
  Iterable<List<RepetitionFeedback>> repetitions, {
  int limit = 3,
}) {
  final counts = <String, int>{};
  final messages = <String, String>{};
  final worst = <String, FeedbackTier>{};
  for (final feedback in repetitions) {
    final seen = <String>{};
    for (final item in feedback) {
      if (item.tier == FeedbackTier.ok) continue;
      if (seen.add(item.check)) {
        counts[item.check] = (counts[item.check] ?? 0) + 1;
      }
      messages.putIfAbsent(item.check, () => item.message);
      final before = worst[item.check];
      if (before == null || item.tier.index > before.index) {
        worst[item.check] = item.tier;
      }
    }
  }
  final ranked =
      [
        for (final check in counts.keys)
          Improvement(
            check: check,
            message: messages[check]!,
            repetitions: counts[check]!,
            worst: worst[check]!,
          ),
      ]..sort((a, b) {
        final often = b.repetitions.compareTo(a.repetitions);
        if (often != 0) return often;
        return b.worst.index.compareTo(a.worst.index);
      });
  return ranked.take(limit).toList();
}

/// "What to improve": the most frequent corrections of one session, in the
/// server's own words, or that there was nothing to correct.
class WhatToImprove extends StatelessWidget {
  const WhatToImprove({
    super.key,
    required this.improvements,
    required this.repetitions,
  });

  final List<Improvement> improvements;

  /// How many repetitions the session had.
  final int repetitions;

  static Color colourOf(FeedbackTier tier) => switch (tier) {
    FeedbackTier.red => AppColors.severityRed,
    FeedbackTier.amber => AppColors.severityAmber,
    FeedbackTier.info => AppColors.severityInfo,
    FeedbackTier.ok => AppColors.severityGreen,
  };

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('What to improve', style: AppTheme.headingSmall),
        const SizedBox(height: 8),
        if (improvements.isEmpty)
          Text(
            'Nothing to correct: every repetition was good form.',
            key: const Key('improve-nothing'),
            style: AppTheme.bodyMedium.copyWith(color: AppColors.textMuted),
          )
        else
          for (final (index, item) in improvements.indexed)
            Padding(
              key: Key('improve-$index'),
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(top: 5),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: colourOf(item.worst),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.message,
                          key: Key('improve-$index-message'),
                          style: AppTheme.bodyMedium.copyWith(
                            fontWeight: FontWeight.w600,
                            color: AppColors.text,
                          ),
                        ),
                        Text(
                          item.howOften(repetitions),
                          key: Key('improve-$index-count'),
                          style: AppTheme.bodyMedium.copyWith(
                            color: AppColors.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
