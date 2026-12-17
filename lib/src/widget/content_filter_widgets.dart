import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

/// Opens a reactive bottom sheet bound directly to [PreferenceSetting] for quick toggling
/// of Gay Mode (with Standard / Strict level) and Smart Full-Color Mode.
Future<void> showContentFilterBottomSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return SafeArea(
        child: Obx(
          () => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: Row(
                    children: [
                      Text(
                        'contentFilter'.tr,
                        style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      if (preferenceSetting.enableGayMode.isTrue || preferenceSetting.enableSmartFullColorMode.isTrue)
                        TextButton(
                          onPressed: () {
                            preferenceSetting.saveEnableGayMode(false);
                            preferenceSetting.saveEnableSmartFullColorMode(false);
                          },
                          child: Text('contentFilterDisableFilter'.tr),
                        ),
                    ],
                  ),
                ),
                SwitchListTile(
                  title: Text('enableGayMode'.tr),
                  subtitle: Text('enableGayModeHint'.tr),
                  value: preferenceSetting.enableGayMode.value,
                  onChanged: preferenceSetting.saveEnableGayMode,
                ),
                if (preferenceSetting.enableGayMode.isTrue)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'gayModeLevel'.tr,
                            style: Theme.of(sheetContext).textTheme.bodyMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SegmentedButton<GayModeLevel>(
                          segments: [
                            ButtonSegment<GayModeLevel>(
                              value: GayModeLevel.standard,
                              label: Text('gayModeLevelStandard'.tr),
                            ),
                            ButtonSegment<GayModeLevel>(
                              value: GayModeLevel.strict,
                              label: Text('gayModeLevelStrict'.tr),
                            ),
                          ],
                          selected: <GayModeLevel>{preferenceSetting.gayModeLevel.value},
                          onSelectionChanged: (Set<GayModeLevel> selected) {
                            if (selected.isNotEmpty) {
                              preferenceSetting.saveGayModeLevel(selected.first);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                SwitchListTile(
                  title: Text('enableSmartFullColorMode'.tr),
                  subtitle: Text('enableSmartFullColorModeHint'.tr),
                  value: preferenceSetting.enableSmartFullColorMode.value,
                  onChanged: preferenceSetting.saveEnableSmartFullColorMode,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Text(
                    'contentFilterExemptHint'.tr,
                    style: Theme.of(sheetContext).textTheme.bodySmall?.copyWith(
                          color: Theme.of(sheetContext).hintColor,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Compact toolbar button bound reactively to [PreferenceSetting].
class ContentFilterQuickButton extends StatelessWidget {
  final VisualDensity? visualDensity;
  final BoxConstraints? constraints;
  final EdgeInsetsGeometry? padding;
  final double iconSize;

  const ContentFilterQuickButton({
    Key? key,
    this.visualDensity,
    this.constraints,
    this.padding,
    this.iconSize = 22,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final bool isActive = preferenceSetting.enableGayMode.isTrue || preferenceSetting.enableSmartFullColorMode.isTrue;
      final Color activeColor = UIConfig.primaryColor(context);
      return IconButton(
        tooltip: 'contentFilter'.tr,
        visualDensity: visualDensity,
        constraints: constraints,
        padding: padding,
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              Icons.tune,
              size: iconSize,
              color: isActive ? activeColor : null,
            ),
            if (isActive)
              Positioned(
                right: -2,
                top: -2,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: activeColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
        onPressed: () => showContentFilterBottomSheet(context),
      );
    });
  }
}

/// Compact summary bar displayed above a gallery list while Gay Mode or Smart Full-Color Mode is active.
class ContentFilterSummaryBar extends StatelessWidget {
  final int hiddenCount;
  final int pendingCount;
  final int unknownCount;
  final bool showUnknown;
  final VoidCallback onToggleUnknown;
  final VoidCallback onOpenSettings;

  const ContentFilterSummaryBar({
    Key? key,
    required this.hiddenCount,
    required this.pendingCount,
    required this.unknownCount,
    required this.showUnknown,
    required this.onToggleUnknown,
    required this.onOpenSettings,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final List<String> activeModes = <String>[];
      if (preferenceSetting.enableGayMode.isTrue) {
        final String levelLabel = preferenceSetting.gayModeLevel.value == GayModeLevel.strict
            ? 'gayModeLevelStrict'.tr
            : 'gayModeLevelStandard'.tr;
        activeModes.add('${'enableGayMode'.tr}($levelLabel)');
      }
      if (preferenceSetting.enableSmartFullColorMode.isTrue) {
        activeModes.add('enableSmartFullColorMode'.tr);
      }
      if (activeModes.isEmpty) {
        return const SizedBox.shrink();
      }

      final ThemeData theme = Theme.of(context);
      return Container(
        margin: const EdgeInsets.fromLTRB(10, 6, 10, 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            InkWell(
              onTap: onOpenSettings,
              borderRadius: BorderRadius.circular(6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tune, size: 15, color: UIConfig.primaryColor(context)),
                  const SizedBox(width: 4),
                  Text(
                    activeModes.join(' + '),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: UIConfig.primaryColor(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            if (hiddenCount > 0)
              Text(
                '${'contentFilterHiddenCount'.tr}: $hiddenCount',
                style: theme.textTheme.labelSmall,
              ),
            if (pendingCount > 0)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: UIConfig.primaryColor(context),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${'contentFilterPendingCount'.tr}: $pendingCount',
                    style: theme.textTheme.labelSmall,
                  ),
                ],
              ),
            if (unknownCount > 0)
              InkWell(
                onTap: onToggleUnknown,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${'contentFilterUnknownSection'.tr}: $unknownCount',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: UIConfig.primaryColor(context),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(
                        showUnknown ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                        color: UIConfig.primaryColor(context),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}

/// Inline action card shown when active filters produce 0 visible items on loaded pages.
class ContentFilterEmptyActionCard extends StatelessWidget {
  final bool canLoadMore;
  final bool isLoading;
  final bool hasError;
  final int unknownCount;
  final int hiddenCount;
  final int pendingCount;
  final bool showUnknown;
  final VoidCallback onContinueLoading;
  final VoidCallback onToggleUnknown;
  final VoidCallback onDisableFilter;
  final VoidCallback onRetry;

  const ContentFilterEmptyActionCard({
    Key? key,
    required this.canLoadMore,
    required this.isLoading,
    required this.hasError,
    required this.unknownCount,
    required this.hiddenCount,
    required this.pendingCount,
    required this.showUnknown,
    required this.onContinueLoading,
    required this.onToggleUnknown,
    required this.onDisableFilter,
    required this.onRetry,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'contentFilterNoMatchHint'.tr,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              '${'contentFilterHiddenCount'.tr}: $hiddenCount  ·  ${'contentFilterUnknownSection'.tr}: $unknownCount'
              '${pendingCount > 0 ? '  ·  ${'contentFilterPendingCount'.tr}: $pendingCount' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canLoadMore && !isLoading && !hasError)
                  FilledButton.tonalIcon(
                    onPressed: onContinueLoading,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text('contentFilterContinueLoading'.tr),
                  ),
                if (hasError && !isLoading)
                  FilledButton.tonalIcon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text('contentFilterRetry'.tr),
                  ),
                if (unknownCount > 0)
                  OutlinedButton.icon(
                    onPressed: onToggleUnknown,
                    icon: Icon(showUnknown ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                    label: Text(
                      showUnknown
                          ? 'contentFilterHideUnknown'.tr
                          : '${'contentFilterViewUnknown'.tr} ($unknownCount)',
                    ),
                  ),
                TextButton.icon(
                  onPressed: onDisableFilter,
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                  label: Text('contentFilterDisableFilter'.tr),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Collapsible section header for folded Unknown / Pending galleries.
class ContentFilterUnknownSectionHeader extends StatelessWidget {
  final int unknownCount;
  final int pendingCount;
  final bool expanded;
  final VoidCallback onTap;

  const ContentFilterUnknownSectionHeader({
    Key? key,
    required this.unknownCount,
    required this.pendingCount,
    required this.expanded,
    required this.onTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        child: Row(
          children: [
            Icon(
              expanded ? Icons.expand_less : Icons.expand_more,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      '${'contentFilterUnknownSection'.tr} ($unknownCount)',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  if (pendingCount > 0) ...[
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: UIConfig.primaryColor(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              expanded ? 'contentFilterHideUnknown'.tr : 'contentFilterViewUnknown'.tr,
              style: theme.textTheme.labelMedium?.copyWith(color: UIConfig.primaryColor(context)),
            ),
          ],
        ),
      ),
    );
  }
}
