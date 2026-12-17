import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/notification/tap_menu_button_notification.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';

import '../../config/ui_config.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_page_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../widget/content_filter_widgets.dart';
import '../../widget/eh_gallery_collection.dart';
import '../../widget/loading_state_indicator.dart';
import 'base_page_logic.dart';
import 'base_page_state.dart';

abstract class BasePage<L extends BasePageLogic, S extends BasePageState> extends StatelessWidget with Scroll2TopPageMixin {
  /// For mobile layout v2
  final bool showMenuButton;
  final bool showJumpButton;
  final bool showFilterButton;
  final bool showScroll2TopButton;
  final bool showTitle;
  final String? name;

  const BasePage({
    Key? key,
    this.showMenuButton = false,
    this.showJumpButton = false,
    this.showFilterButton = false,
    this.showScroll2TopButton = false,
    this.showTitle = false,
    this.name,
  }) : super(key: key);

  L get logic;

  S get state;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<L>(
      global: false,
      init: logic,
      builder: (_) => Scaffold(
        backgroundColor: UIConfig.backGroundColor(context),
        appBar: showFilterButton || showJumpButton || showMenuButton || showTitle || logic.enableContentFilter ? buildAppBar(context) : null,
        body: SafeArea(child: buildBody(context)),
        floatingActionButton: showScroll2TopButton ? buildFloatingActionButton() : null,
      ),
    );
  }

  AppBar? buildAppBar(BuildContext context) {
    return AppBar(
      leading: showMenuButton ? buildAppBarMenuButton(context) : null,
      title: showTitle ? Text(name!) : null,
      centerTitle: true,
      actions: buildAppBarActions(),
    );
  }

  Widget buildAppBarMenuButton(BuildContext context) {
    return IconButton(
      icon: Icon(Icons.menu, size: 20),
      onPressed: () => TapMenuButtonNotification().dispatch(context),
    );
  }

  List<Widget> buildAppBarActions() {
    return [
      if (logic.enableContentFilter) const ContentFilterQuickButton(),
      if (showJumpButton && state.galleries.isNotEmpty)
        IconButton(icon: const Icon(Icons.send, size: 20), onPressed: logic.handleTapJumpButton),
      if (showFilterButton) IconButton(icon: const Icon(Icons.filter_alt_outlined, size: 28), onPressed: logic.handleTapFilterButton),
    ];
  }

  Widget buildBody(BuildContext context) {
    return buildListBody(context);
  }

  Widget buildListBody(BuildContext context) {
    return GetBuilder<L>(
      id: logic.bodyId,
      global: false,
      init: logic,
      builder: (_) {
        final bool hasFilteredContentToShow = logic.isContentFilterActive &&
            (state.rawGalleries.isNotEmpty ||
                state.unknownGalleries.isNotEmpty ||
                state.contentFilteredHiddenCount > 0 ||
                state.contentFilterPausedOnEmptyPages);

        if (state.galleries.isEmpty && !hasFilteredContentToShow && state.loadingState != LoadingState.idle) {
          return buildCenterStatusIndicator();
        }

        return NotificationListener<UserScrollNotification>(
          onNotification: logic.onUserScroll,
          child: EHWheelSpeedController(
            controller: state.scrollController,
            child: CustomScrollView(
              key: state.pageStorageKey,
              controller: state.scrollController,
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
              slivers: <Widget>[
                buildPullDownIndicator(),
                if (logic.isContentFilterActive) buildContentFilterSummaryBar(context),
                if (state.galleries.isNotEmpty)
                  buildGalleryCollection(context)
                else if (logic.isContentFilterActive && hasFilteredContentToShow)
                  buildContentFilterEmptyActionCard(context),
                if (logic.isContentFilterActive && state.unknownGalleries.isNotEmpty) buildContentFilterUnknownHeader(context),
                if (logic.isContentFilterActive && state.unknownGalleries.isNotEmpty && state.showUnknownGalleries)
                  buildUnknownGalleryCollection(context),
                buildLoadMoreIndicator(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget buildContentFilterSummaryBar(BuildContext context) {
    return SliverToBoxAdapter(
      child: ContentFilterSummaryBar(
        hiddenCount: state.contentFilteredHiddenCount,
        pendingCount: state.contentFilterPendingCount,
        unknownCount: state.unknownGalleries.length,
        showUnknown: state.showUnknownGalleries,
        onToggleUnknown: logic.toggleShowUnknownGalleries,
        onOpenSettings: () => showContentFilterBottomSheet(context),
      ),
    );
  }

  Widget buildContentFilterEmptyActionCard(BuildContext context) {
    return SliverToBoxAdapter(
      child: ContentFilterEmptyActionCard(
        canLoadMore: logic.canLoadMorePages,
        isLoading: state.loadingState == LoadingState.loading,
        hasError: state.loadingState == LoadingState.error,
        unknownCount: state.unknownGalleries.length,
        hiddenCount: state.contentFilteredHiddenCount,
        pendingCount: state.contentFilterPendingCount,
        showUnknown: state.showUnknownGalleries,
        onContinueLoading: logic.loadMore,
        onToggleUnknown: logic.toggleShowUnknownGalleries,
        onDisableFilter: logic.disableContentFilters,
        onRetry: logic.loadMore,
      ),
    );
  }

  Widget buildContentFilterUnknownHeader(BuildContext context) {
    return SliverToBoxAdapter(
      child: ContentFilterUnknownSectionHeader(
        unknownCount: state.unknownGalleries.length,
        pendingCount: state.contentFilterPendingCount,
        expanded: state.showUnknownGalleries,
        onTap: logic.toggleShowUnknownGalleries,
      ),
    );
  }

  Widget buildUnknownGalleryCollection(BuildContext context) {
    return Obx(
      () => EHGalleryCollection(
        key: ValueKey('unknown_${state.galleryCollectionKey}'),
        context: context,
        galleries: state.unknownGalleries,
        listMode: styleSetting.pageListMode[state.route] ?? styleSetting.listMode.value,
        loadingState: LoadingState.noMore,
        handleTapCard: logic.handleTapGalleryCard,
        handleLongPressCard: (gallery, position) => logic.handleLongPressCard(context, gallery, position: position),
        handleSecondaryTapCard: (gallery, position) => logic.handleSecondaryTapCard(context, gallery, position: position),
        handleLoadMore: null,
      ),
    );
  }

  Widget buildCenterStatusIndicator() {
    return Center(
      child: GetBuilder<L>(
        id: logic.loadingStateId,
        global: false,
        init: logic,
        builder: (_) => LoadingStateIndicator(
          loadingState: state.loadingState,
          errorTapCallback: () {
            log.info('CenterStatusIndicator errorTapCallback => loadMore');
            logic.loadMore();
          },
          noDataTapCallback: () {
            log.info('CenterStatusIndicator noDataTapCallback => loadMore');
            logic.loadMore();
          },
        ),
      ),
    );
  }

  Widget buildPullDownIndicator() {
    return CupertinoSliverRefreshControl(
      refreshTriggerPullDistance: UIConfig.refreshTriggerPullDistance,
      onRefresh: logic.handlePullDown,
    );
  }

  Widget buildLoadMoreIndicator() {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 16, bottom: 40),
      sliver: SliverToBoxAdapter(
        child: GetBuilder<L>(
          id: logic.loadingStateId,
          global: false,
          init: logic,
          builder: (_) => LoadingStateIndicator(
            loadingState: state.loadingState,
            idleWidgetBuilder: state.contentFilterPausedOnEmptyPages && logic.isContentFilterActive
                ? () => state.galleries.isEmpty
                    ? const SizedBox.shrink()
                    : FilledButton.tonalIcon(
                        onPressed: logic.loadMore,
                        icon: const Icon(Icons.download_outlined, size: 18),
                        label: Text('contentFilterContinueLoading'.tr),
                      )
                : null,
            errorTapCallback: () {
              log.info('LoadMoreIndicator errorTapCallback => loadMore');
              logic.loadMore();
            },
          ),
        ),
      ),
    );
  }

  Widget buildGalleryCollection(BuildContext context) {
    return Obx(
      () => EHGalleryCollection(
        key: state.galleryCollectionKey,
        context: context,
        galleries: state.galleries,
        listMode: styleSetting.pageListMode[state.route] ?? styleSetting.listMode.value,
        loadingState: state.loadingState,
        handleTapCard: logic.handleTapGalleryCard,
        handleLongPressCard: (gallery, position) => logic.handleLongPressCard(context, gallery, position: position),
        handleSecondaryTapCard: (gallery, position) => logic.handleSecondaryTapCard(context, gallery, position: position),
        handleLoadMore: state.contentFilterPausedOnEmptyPages ? null : logic.loadMore,
      ),
    );
  }
}
