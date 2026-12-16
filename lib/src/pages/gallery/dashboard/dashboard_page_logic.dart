import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_state.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';

import '../../../consts/eh_consts.dart';
import '../../../exception/eh_site_exception.dart';
import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../model/gallery.dart';
import '../../../model/gallery_page.dart';
import '../../../network/eh_request.dart';
import '../../../service/content_filter/content_filter_models.dart';
import '../../../service/content_filter/gay_mode_classifier.dart';
import '../../../utils/eh_spider_parser.dart';
import '../../../service/log.dart';
import '../../../utils/snack_util.dart';
import '../../../widget/loading_state_indicator.dart';

class DashboardPageLogic extends BasePageLogic {
  final String ranklistId = 'ranklistId';
  final String popularListId = 'popularListId';
  final String galleryListId = 'galleryListId';

  @override
  bool get autoLoadForFirstTime => false;

  @override
  bool get useSearchConfig => true;

  @override
  String get searchConfigKey => 'DashboardPageLogic';

  @override
  DashboardPageState state = DashboardPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Future<void> onReady() async {
    loadMore();
    loadRanklist();
    loadPopular();
  }

  @override
  void onContentFilterSettingsChanged() {
    super.onContentFilterSettingsChanged();
    _recomputeRanklistSection(generation: contentFilterGeneration);
    _recomputePopularSection(generation: contentFilterGeneration);
    update([ranklistId, popularListId, galleryListId]);
  }

  void _recomputeRanklistSection({required int generation}) {
    final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
      rawGalleries: state.rawRanklistGalleries,
      config: effectiveContentFilterConfig,
      fullColorVerdictLookup: fullColorService.getCachedVerdict,
    );
    state.ranklistGalleries = partition.visible;
    preloadCoversIfNeeded(partition.visible);
    if (isContentFilterActive) {
      scheduleFullColorProbes(
        partition.galleriesNeedingFullColorProbe,
        generation: generation,
        onVerdictReady: () {
          final ContentFilterPartition updated = GayModeClassifier.partitionGalleries(
            rawGalleries: state.rawRanklistGalleries,
            config: effectiveContentFilterConfig,
            fullColorVerdictLookup: fullColorService.getCachedVerdict,
          );
          state.ranklistGalleries = updated.visible;
          update([ranklistId]);
        },
      );
    }
  }

  void _recomputePopularSection({required int generation}) {
    final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
      rawGalleries: state.rawPopularGalleries,
      config: effectiveContentFilterConfig,
      fullColorVerdictLookup: fullColorService.getCachedVerdict,
    );
    state.popularGalleries = partition.visible;
    preloadCoversIfNeeded(partition.visible);
    if (isContentFilterActive) {
      scheduleFullColorProbes(
        partition.galleriesNeedingFullColorProbe,
        generation: generation,
        onVerdictReady: () {
          final ContentFilterPartition updated = GayModeClassifier.partitionGalleries(
            rawGalleries: state.rawPopularGalleries,
            config: effectiveContentFilterConfig,
            fullColorVerdictLookup: fullColorService.getCachedVerdict,
          );
          state.popularGalleries = updated.visible;
          update([popularListId]);
        },
      );
    }
  }

  Future<void> loadRanklist() async {
    if (state.ranklistLoadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.ranklistLoadingState;
    state.ranklistLoadingState = LoadingState.loading;
    if (prevState == LoadingState.error || prevState == LoadingState.noData) {
      update([ranklistId]);
    }

    log.info('Get ranklist data');

    List<dynamic> galleriesAndPageInfo;
    try {
      galleriesAndPageInfo = await ehRequest.requestRanklistPage(
        ranklistType: RanklistType.day,
        pageNo: 0,
        parser: EHSpiderParser.ranklistPage2GalleryPageInfo,
      );
    } on DioException catch (e) {
      log.error('getRanklistFailed'.tr, e.errorMsg);
      snack('getRanklistFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.ranklistLoadingState = LoadingState.error;
      update([ranklistId]);
      return;
    } on EHSiteException catch (e) {
      log.error('getRanklistFailed'.tr, e.message);
      snack('getRanklistFailed'.tr, e.message, isShort: true);
      state.ranklistLoadingState = LoadingState.error;
      update([ranklistId]);
      return;
    }

    final int requestGeneration = contentFilterGeneration;
    final List<Gallery> rawGalleries = await super.postHandleNewGalleries(galleriesAndPageInfo[0], cleanDuplicate: false);
    state.rawRanklistGalleries = List<Gallery>.from(rawGalleries);
    _recomputeRanklistSection(generation: requestGeneration);

    state.ranklistLoadingState = LoadingState.success;
    update([ranklistId]);
  }

  Future<void> loadPopular() async {
    if (state.popularLoadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.popularLoadingState;
    state.popularLoadingState = LoadingState.loading;
    if (prevState == LoadingState.error || prevState == LoadingState.noData) {
      update([popularListId]);
    }

    log.info('Get popular list data');

    GalleryPageInfo galleriesPage;
    try {
      galleriesPage = await ehRequest.requestGalleryPage(
        url: EHConsts.EPopular,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );
    } on DioException catch (e) {
      log.error('getPopularListFailed'.tr, e.errorMsg);
      snack('getPopularListFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.popularLoadingState = LoadingState.error;
      update([popularListId]);
      return;
    } on EHSiteException catch (e) {
      log.error('getPopularListFailed'.tr, e.message);
      snack('getPopularListFailed'.tr, e.message, isShort: true);
      state.popularLoadingState = LoadingState.error;
      update([popularListId]);
      return;
    }

    final int requestGeneration = contentFilterGeneration;
    final List<Gallery> rawGalleries = await super.postHandleNewGalleries(galleriesPage.galleries, cleanDuplicate: false);
    state.rawPopularGalleries = List<Gallery>.from(rawGalleries);
    _recomputePopularSection(generation: requestGeneration);

    state.popularLoadingState = LoadingState.success;
    update([popularListId]);
  }

  /// pull-down to refresh ranklist & popular & galleries, we need to sync loading state manually because [handleRefresh] doesn't
  /// refresh loading state
  Future<void> handleRefreshTotalPage() async {
    state.loadingState = LoadingState.loading;
    update([loadingStateId]);

    loadRanklist();
    loadPopular();

    await super.handleRefresh(updateId: galleryListId);

    if (state.refreshState == LoadingState.error) {
      state.loadingState = LoadingState.error;
    }
    update([bodyId, galleryListId, loadingStateId]);
  }
}
