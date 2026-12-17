import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';
import 'package:jhentai/src/service/content_filter/gay_mode_classifier.dart';
import 'package:jhentai/src/service/content_filter/smart_full_color_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../exception/eh_site_exception.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/gallery.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/local_block_rule_service.dart';
import '../../service/tag_translation_service.dart';
import '../../setting/user_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../service/log.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../../utils/toast_util.dart';
import '../../utils/uuid_util.dart';
import '../../widget/loading_state_indicator.dart';
import '../details/details_page_logic.dart';
import 'base_page_state.dart';

abstract class BasePageLogic extends GetxController with Scroll2TopLogicMixin {
  BasePageState get state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  final String appBarId = 'appBarId';
  final String bodyId = 'bodyId';
  final String refreshStateId = 'refreshStateId';
  final String loadingStateId = 'loadingStateId';

  bool get useSearchConfig;

  String get searchConfigKey => runtimeType.toString();

  bool get autoLoadForFirstTime => true;

  bool get autoLoadNeedLogin => false;

  /// Whether Gay Mode & Smart Full-Color Mode apply to this page.
  /// Favorites and History override this to `false` (exempt by default, zero probes).
  bool get enableContentFilter => true;

  /// Maximum number of additional pages auto-fetched when a page yields 0 passing items.
  static const int maxContentFilterAutoFetchExtraPages = 2;

  int _contentFilterGeneration = 0;

  int get contentFilterGeneration => _contentFilterGeneration;

  final Map<String, FullColorVerdict> _transientFullColorVerdicts = <String, FullColorVerdict>{};

  Worker? _contentFilterWorker;

  SmartFullColorService get fullColorService => smartFullColorService;

  ContentFilterConfig get currentContentFilterConfig => ContentFilterConfig(
        enableGayMode: preferenceSetting.enableGayMode.value,
        gayModeLevel: preferenceSetting.gayModeLevel.value,
        enableSmartFullColorMode: preferenceSetting.enableSmartFullColorMode.value,
      );

  ContentFilterConfig get effectiveContentFilterConfig =>
      enableContentFilter ? currentContentFilterConfig : const ContentFilterConfig();

  bool get isContentFilterActive => enableContentFilter && currentContentFilterConfig.isActive;

  bool get canLoadMorePages => state.nextGid != null;

  @override
  Future<void> onInit() async {
    super.onInit();

    if (enableContentFilter) {
      _contentFilterWorker = everAll(
        [
          preferenceSetting.enableGayMode,
          preferenceSetting.gayModeLevel,
          preferenceSetting.enableSmartFullColorMode,
        ],
        (_) => onContentFilterSettingsChanged(),
      );
    }

    if (useSearchConfig) {
      localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: searchConfigKey).then((searchConfigString) {
        if (searchConfigString != null) {
          Map<String, dynamic> map = jsonDecode(searchConfigString);
          state.searchConfig = SearchConfig.fromJson(map);
        }
      }).whenComplete(() {
        state.searchConfigInitCompleter.complete();
      });
    } else {
      state.searchConfigInitCompleter.complete();
    }

    if (autoLoadForFirstTime) {
      if (autoLoadNeedLogin && !userSetting.hasLoggedIn()) {
        state.loadingState = LoadingState.noData;
        updateSafely([bodyId]);
        Get.engine.addPostFrameCallback((_) => toast('needLoginToOperate'.tr));
        return;
      }

      loadMore();
    }
  }

  @override
  void onClose() {
    _contentFilterGeneration++;
    _transientFullColorVerdicts.clear();
    fullColorService.pruneCancelledProbes();
    _contentFilterWorker?.dispose();
    _contentFilterWorker = null;
    super.onClose();
  }

  int bumpContentFilterGeneration() {
    _contentFilterGeneration++;
    _transientFullColorVerdicts.clear();
    fullColorService.pruneCancelledProbes();
    return _contentFilterGeneration;
  }

  void resetContentFilterState({bool clearRaw = true}) {
    bumpContentFilterGeneration();
    if (clearRaw) {
      state.rawGalleries.clear();
    }
    state.galleries.clear();
    state.unknownGalleries.clear();
    state.contentFilteredHiddenCount = 0;
    state.contentFilterPendingCount = 0;
    state.contentFilterPausedOnEmptyPages = false;
  }

  void toggleShowUnknownGalleries() {
    state.showUnknownGalleries = !state.showUnknownGalleries;
    updateSafely([bodyId]);
  }

  Future<void> disableContentFilters() async {
    await preferenceSetting.saveEnableGayMode(false);
    await preferenceSetting.saveEnableSmartFullColorMode(false);
  }

  void onContentFilterSettingsChanged() {
    if (!enableContentFilter) {
      return;
    }
    final int generation = bumpContentFilterGeneration();
    state.contentFilterPausedOnEmptyPages = false;
    final ContentFilterPartition partition = recomputeContentFilterFromRaw(preloadVisibleCovers: true);
    recomputeLoadingStateAfterFilterChange();
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: generation);
    }
    updateSafely();
  }

  void recomputeLoadingStateAfterFilterChange() {
    if (state.loadingState == LoadingState.loading) {
      return;
    }
    if (state.rawGalleries.isEmpty && !canLoadMorePages && state.prevGid == null) {
      state.loadingState = LoadingState.noData;
    } else if (!canLoadMorePages) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }
  }

  FullColorVerdict? lookupFullColorVerdict(Gallery gallery) {
    return fullColorService.getCachedVerdict(gallery) ?? _transientFullColorVerdicts[gallery.galleryUrl.url];
  }

  ContentFilterPartition recomputeContentFilterFromRaw({bool preloadVisibleCovers = false}) {
    final ContentFilterPartition partition = GayModeClassifier.partitionGalleries(
      rawGalleries: state.rawGalleries,
      config: effectiveContentFilterConfig,
      fullColorVerdictLookup: lookupFullColorVerdict,
    );

    state.galleries = partition.visible;
    state.unknownGalleries = partition.unknown;
    state.contentFilteredHiddenCount = partition.hiddenCount;
    state.contentFilterPendingCount = partition.pendingCount;

    if (preloadVisibleCovers) {
      preloadCoversIfNeeded(partition.visible);
    }

    return partition;
  }

  void scheduleFullColorProbes(
    List<Gallery> candidates, {
    required int generation,
    VoidCallback? onVerdictReady,
  }) {
    if (!enableContentFilter || !currentContentFilterConfig.enableSmartFullColorMode || candidates.isEmpty) {
      return;
    }

    bool isProbeCancelled() =>
        isClosed ||
        generation != _contentFilterGeneration ||
        !enableContentFilter ||
        !currentContentFilterConfig.enableSmartFullColorMode;

    for (final Gallery gallery in candidates) {
      fullColorService.analyzeGallery(gallery, isCancelled: isProbeCancelled).then((FullColorVerdict verdict) {
        if (isProbeCancelled()) {
          return;
        }
        if (verdict.isTransientError && verdict.reason != 'cancelled') {
          _transientFullColorVerdicts[gallery.galleryUrl.url] = verdict;
        } else if (!verdict.isTransientError) {
          _transientFullColorVerdicts.remove(gallery.galleryUrl.url);
        }
        if (onVerdictReady != null) {
          onVerdictReady();
          return;
        }
        final Set<String> prevVisibleUrls = state.galleries.map((g) => g.galleryUrl.url).toSet();
        recomputeContentFilterFromRaw();
        final List<Gallery> newlyVisible = state.galleries.where((g) => !prevVisibleUrls.contains(g.galleryUrl.url)).toList();
        if (newlyVisible.isNotEmpty) {
          state.contentFilterPausedOnEmptyPages = false;
          preloadCoversIfNeeded(newlyVisible);
        }
        updateSafely();
      });
    }
  }

  void showErrorSnack(String title, String message, {bool isShort = true, VoidCallback? onPressed}) {
    if (Get.context == null) {
      return;
    }
    snack(title, message, isShort: isShort, onPressed: onPressed);
  }

  void preloadCoversIfNeeded(List<Gallery> galleries) {
    if (!preferenceSetting.preloadGalleryCover.isTrue) {
      return;
    }
    for (final Gallery gallery in galleries) {
      if (!gallery.blockedByLocalRules) {
        getNetworkImageData(gallery.cover.url, useCache: true);
      }
    }
  }

  /// pull-down
  Future<void> handlePullDown() async {
    if (state.prevGid == null) {
      return handleRefresh();
    }

    return loadBefore();
  }

  /// not clear current data before refresh
  /// [updateId] is for subclass to override
  Future<void> handleRefresh({String? updateId}) async {
    if (state.refreshState == LoadingState.loading) {
      return;
    }

    state.refreshState = LoadingState.loading;
    updateSafely([refreshStateId]);

    final int requestGeneration = bumpContentFilterGeneration();

    GalleryPageInfo galleryPage;
    try {
      galleryPage = await getGalleryPage();
    } on DioException catch (e) {
      log.error('refreshGalleryFailed'.tr, e.errorMsg);
      showErrorSnack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.refreshState = LoadingState.error;
      updateSafely([refreshStateId]);
      return;
    } on EHSiteException catch (e) {
      log.error('refreshGalleryFailed'.tr, e.message);
      showErrorSnack(
        'refreshGalleryFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.refreshState = LoadingState.error;
      updateSafely([refreshStateId]);
      return;
    } catch (e) {
      log.error('refreshGalleryFailed'.tr, e.toString());
      showErrorSnack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
      state.refreshState = LoadingState.error;
      updateSafely([refreshStateId]);
      return;
    }

    if (isClosed || requestGeneration != _contentFilterGeneration) {
      state.refreshState = LoadingState.idle;
      return;
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries, cleanDuplicate: false);
    if (isClosed || requestGeneration != _contentFilterGeneration) {
      state.refreshState = LoadingState.idle;
      return;
    }

    state.rawGalleries = List<Gallery>.from(galleries);
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());
    state.contentFilterPausedOnEmptyPages = false;

    ContentFilterPartition partition = recomputeContentFilterFromRaw(preloadVisibleCovers: true);
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    bool hitExtraPageError = false;
    int extraPagesFetched = 0;
    String? prevCursor;
    while (isContentFilterActive &&
        state.galleries.isEmpty &&
        state.nextGid != null &&
        state.nextGid != prevCursor &&
        extraPagesFetched < maxContentFilterAutoFetchExtraPages) {
      prevCursor = state.nextGid;
      extraPagesFetched++;
      GalleryPageInfo nextPage;
      try {
        nextPage = await getGalleryPage(nextGid: prevCursor);
      } on DioException catch (e) {
        log.error('refreshGalleryFailed'.tr, e.errorMsg);
        showErrorSnack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
        hitExtraPageError = true;
        break;
      } on EHSiteException catch (e) {
        log.error('refreshGalleryFailed'.tr, e.message);
        showErrorSnack(
          'refreshGalleryFailed'.tr,
          e.message,
          isShort: true,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        hitExtraPageError = true;
        break;
      } catch (e) {
        log.error('refreshGalleryFailed'.tr, e.toString());
        showErrorSnack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
        hitExtraPageError = true;
        break;
      }

      if (isClosed || requestGeneration != _contentFilterGeneration) {
        state.refreshState = LoadingState.idle;
        return;
      }

      final List<Gallery> extraGalleries = await postHandleNewGalleries(nextPage.galleries);
      if (isClosed || requestGeneration != _contentFilterGeneration) {
        state.refreshState = LoadingState.idle;
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(extraGalleries);
      state.totalCount = nextPage.totalCount;
      state.nextGid = nextPage.nextGid;
      state.favoriteSortOrder = nextPage.favoriteSortOrder;

      partition = recomputeContentFilterFromRaw();
      if (state.galleries.length > prevVisibleCount) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    state.refreshState = LoadingState.idle;

    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.nextGid == null && state.prevGid == null && state.rawGalleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty && !isContentFilterActive) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
      if (isContentFilterActive && state.galleries.isEmpty) {
        state.contentFilterPausedOnEmptyPages = true;
      }
    }

    if (updateId != null) {
      updateSafely([updateId]);
    } else {
      updateSafely();
    }
  }

  /// clear current data first, then refresh
  Future<void> handleClearAndRefresh() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    state.loadingState = LoadingState.loading;

    resetContentFilterState();
    state.prevGid = null;
    state.nextGid = null;
    state.seek = DateTime.now();
    state.totalCount = null;
    state.favoriteSortOrder = null;

    jump2Top();

    updateSafely();

    return loadMore(checkLoadingState: false);
  }

  /// pull-down to load page before(after jumping to a certain page), after load, we must restore [state.downloadState]
  /// to [prevState] in case of [prevState] is [noMore]
  Future<void> loadBefore() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;
    final int requestGeneration = _contentFilterGeneration;

    GalleryPageInfo galleryPage;
    try {
      galleryPage = await getGalleryPage(prevGid: state.prevGid);
    } on DioException catch (e) {
      log.error('getGalleriesFailed'.tr, e.errorMsg);
      showErrorSnack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    } on EHSiteException catch (e) {
      log.error('getGalleriesFailed'.tr, e.message);
      showErrorSnack(
        'getGalleriesFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      log.error('getGalleriesFailed'.tr, e.toString());
      showErrorSnack('getGalleriesFailed'.tr, e.toString(), isShort: true);
      state.loadingState = prevState;
      updateSafely([loadingStateId]);
      return;
    }

    if (isClosed || requestGeneration != _contentFilterGeneration) {
      state.loadingState = prevState;
      return;
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);
    if (isClosed || requestGeneration != _contentFilterGeneration) {
      state.loadingState = prevState;
      return;
    }

    final Set<String> prevVisibleUrls = state.galleries.map((g) => g.galleryUrl.url).toSet();
    state.rawGalleries.insertAll(0, galleries);
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;

    final ContentFilterPartition partition = recomputeContentFilterFromRaw();
    final List<Gallery> newlyVisible = state.galleries.where((g) => !prevVisibleUrls.contains(g.galleryUrl.url)).toList();
    preloadCoversIfNeeded(newlyVisible);
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    state.loadingState = prevState;

    updateSafely();
  }

  /// has scrolled to bottom, so need to load more data.
  Future<void> loadMore({bool checkLoadingState = true}) async {
    if (checkLoadingState && state.loadingState == LoadingState.loading) {
      return;
    }

    final int requestGeneration = _contentFilterGeneration;
    state.loadingState = LoadingState.loading;
    state.contentFilterPausedOnEmptyPages = false;
    updateSafely([loadingStateId]);

    int extraPagesFetched = 0;
    int totalAddedVisible = 0;
    bool hitExtraPageError = false;

    while (true) {
      final String? currentNextGid = state.nextGid;

      GalleryPageInfo galleryPage;
      try {
        galleryPage = await getGalleryPage(nextGid: currentNextGid);
      } on DioException catch (e) {
        log.error('getGalleriesFailed'.tr, e.errorMsg);
        showErrorSnack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
        if (extraPagesFetched == 0) {
          state.loadingState = LoadingState.error;
          updateSafely([loadingStateId]);
          return;
        }
        hitExtraPageError = true;
        break;
      } on EHSiteException catch (e) {
        log.error('getGalleriesFailed'.tr, e.message);
        showErrorSnack(
          'getGalleriesFailed'.tr,
          e.message,
          isShort: true,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        if (extraPagesFetched == 0) {
          state.loadingState = LoadingState.error;
          updateSafely([loadingStateId]);
          return;
        }
        hitExtraPageError = true;
        break;
      } catch (e) {
        log.error('getGalleriesFailed'.tr, e.toString());
        showErrorSnack('getGalleriesFailed'.tr, e.toString(), isShort: true);
        if (extraPagesFetched == 0) {
          state.loadingState = LoadingState.error;
          updateSafely([loadingStateId]);
          return;
        }
        hitExtraPageError = true;
        break;
      }

      if (isClosed || requestGeneration != _contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);
      if (isClosed || requestGeneration != _contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(galleries);
      state.totalCount = galleryPage.totalCount;
      final String? fetchedNextGid = galleryPage.nextGid;
      state.nextGid = fetchedNextGid;
      state.favoriteSortOrder = galleryPage.favoriteSortOrder;

      final ContentFilterPartition partition = recomputeContentFilterFromRaw();
      final int addedVisible = math.max(0, state.galleries.length - prevVisibleCount);
      totalAddedVisible += addedVisible;
      if (addedVisible > 0) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      if (isContentFilterActive) {
        scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
      }

      final bool shouldAutoFetchNextPage = isContentFilterActive &&
          totalAddedVisible == 0 &&
          fetchedNextGid != null &&
          fetchedNextGid != currentNextGid &&
          extraPagesFetched < maxContentFilterAutoFetchExtraPages;

      if (!shouldAutoFetchNextPage) {
        break;
      }

      extraPagesFetched++;
    }

    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.nextGid == null && state.prevGid == null && state.rawGalleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty && !isContentFilterActive) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
      if (isContentFilterActive && totalAddedVisible == 0) {
        state.contentFilterPausedOnEmptyPages = true;
      }
    }

    updateSafely();
  }

  Future<void> jumpPage(DateTime dateTime) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    log.info('Jump page to $dateTime');

    resetContentFilterState();
    final int requestGeneration = _contentFilterGeneration;
    state.loadingState = LoadingState.loading;
    updateSafely();

    if (state.scrollController.hasClients) {
      state.scrollController.jumpTo(0);
    }

    GalleryPageInfo galleryPage;
    try {
      galleryPage = await getGalleryPage(nextGid: state.nextGid, prevGid: state.prevGid, seek: dateTime);
    } on DioException catch (e) {
      log.error('getGalleriesFailed'.tr, e.errorMsg);
      showErrorSnack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } on EHSiteException catch (e) {
      log.error('getGalleriesFailed'.tr, e.message);
      showErrorSnack(
        'getGalleriesFailed'.tr,
        e.message,
        isShort: true,
        onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
      );
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      log.error('getGalleriesFailed'.tr, e.toString());
      showErrorSnack('getGalleriesFailed'.tr, e.toString(), isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    if (isClosed || requestGeneration != _contentFilterGeneration) {
      if (!isClosed) {
        state.loadingState = LoadingState.idle;
        recomputeLoadingStateAfterFilterChange();
        updateSafely([loadingStateId]);
      }
      return;
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);
    if (isClosed || requestGeneration != _contentFilterGeneration) {
      if (!isClosed) {
        state.loadingState = LoadingState.idle;
        recomputeLoadingStateAfterFilterChange();
        updateSafely([loadingStateId]);
      }
      return;
    }

    state.rawGalleries = List<Gallery>.from(galleries);
    state.totalCount = galleryPage.totalCount;
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());
    state.seek = dateTime;

    ContentFilterPartition partition = recomputeContentFilterFromRaw(preloadVisibleCovers: true);
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    bool hitExtraPageError = false;
    int extraPagesFetched = 0;
    String? prevCursor;
    while (isContentFilterActive &&
        state.galleries.isEmpty &&
        state.nextGid != null &&
        state.nextGid != prevCursor &&
        extraPagesFetched < maxContentFilterAutoFetchExtraPages) {
      prevCursor = state.nextGid;
      extraPagesFetched++;
      GalleryPageInfo nextPage;
      try {
        nextPage = await getGalleryPage(nextGid: prevCursor);
      } catch (e) {
        log.error('getGalleriesFailed'.tr, e.toString());
        showErrorSnack('getGalleriesFailed'.tr, e.toString(), isShort: true);
        hitExtraPageError = true;
        break;
      }

      if (isClosed || requestGeneration != _contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final List<Gallery> extraGalleries = await postHandleNewGalleries(nextPage.galleries);
      if (isClosed || requestGeneration != _contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(extraGalleries);
      state.totalCount = nextPage.totalCount;
      state.nextGid = nextPage.nextGid;
      state.favoriteSortOrder = nextPage.favoriteSortOrder;

      partition = recomputeContentFilterFromRaw();
      if (state.galleries.length > prevVisibleCount) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.nextGid == null && state.prevGid == null && state.rawGalleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.prevGid == null && state.galleries.isEmpty && !isContentFilterActive) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
      if (isContentFilterActive && state.galleries.isEmpty) {
        state.contentFilterPausedOnEmptyPages = true;
      }
    }

    updateSafely();
  }

  Future<void> handleTapJumpButton() async {
    DateTime? dateTime = await showDatePicker(
      context: Get.context!,
      initialDate: state.seek,
      currentDate: DateTime.now(),
      firstDate: DateTime(2007),
      lastDate: DateTime.now(),
      initialEntryMode: DatePickerEntryMode.calendarOnly,
    );

    if (dateTime != null) {
      jumpPage(dateTime);
    }
  }

  Future<void> handleTapFilterButton([EHSearchConfigDialogType searchConfigDialogType = EHSearchConfigDialogType.filter]) async {
    await state.searchConfigInitCompleter.future;

    Map<String, dynamic>? result = await Get.dialog(
      EHSearchConfigDialog(searchConfig: state.searchConfig, type: searchConfigDialogType),
    );

    if (result == null) {
      return;
    }

    SearchConfig searchConfig = result['searchConfig'];
    state.searchConfig = searchConfig;

    /// No need to save at search page
    if (useSearchConfig) {
      await saveSearchConfig(searchConfig);
    }

    handleClearAndRefresh();
  }

  void handleTapGalleryCard(Gallery gallery) async {
    toRoute(
      Routes.details,
      arguments: DetailsPageArgument(galleryUrl: gallery.galleryUrl, gallery: gallery),
    );
  }

  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) async {}

  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) async {}

  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek}) async {
    log.info('$runtimeType get data, prevGid:$prevGid, nextGid:$nextGid');

    await state.searchConfigInitCompleter.future;

    return ehRequest.requestGalleryPage(
      prevGid: prevGid,
      nextGid: nextGid,
      seek: seek,
      searchConfig: state.searchConfig,
      parser: EHSpiderParser.galleryPage2GalleryPageInfo,
    );
  }

  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig),
    );
  }

  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async {
    final List<Gallery> working = List<Gallery>.from(galleries);
    if (cleanDuplicate) {
      _cleanDuplicateGallery(working);
    }

    await translateGalleryTagsIfNeeded(working);

    List<Gallery> filteredGalleries = await _filterByBlockingRules(working);

    return filteredGalleries;
  }

  /// deal with the first and last page (check against retained raw galleries so hidden/folded items aren't duplicated)
  void _cleanDuplicateGallery(List<Gallery> newGalleries) {
    final Set<String> existingUrls = state.rawGalleries.map((e) => e.galleryUrl.url).toSet();
    newGalleries.removeWhere((newGallery) => existingUrls.contains(newGallery.galleryUrl.url));
  }

  Future<List<Gallery>> _filterByBlockingRules(List<Gallery> newGalleries) async {
    if (newGalleries.isEmpty) {
      return newGalleries;
    }

    // if all galleries are filtered, we keep the first one to indicate it
    List<Gallery> filteredGalleries = await executeBlockingRules(newGalleries);
    if (filteredGalleries.isNotEmpty) {
      return filteredGalleries;
    } else {
      return newGalleries.sublist(0, 1).map((g) => g..blockedByLocalRules = true).toList();
    }
  }

  @protected
  Future<List<Gallery>> executeBlockingRules(List<Gallery> newGalleries) {
    return localBlockRuleService.executeRules(newGalleries);
  }

  @protected
  Future<void> translateGalleryTagsIfNeeded(List<Gallery> galleries) async {
    await Future.wait(galleries.map((gallery) {
      return tagTranslationService.translateTagsIfNeeded(gallery.tags);
    }).toList());
  }
}
