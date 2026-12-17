import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/service/content_filter/content_filter_models.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../model/gallery.dart';
import '../../service/log.dart';
import '../../utils/uuid_util.dart';
import '../../widget/jump_page_dialog.dart';
import '../../widget/loading_state_indicator.dart';
import 'old_base_page_state.dart';

/// load pages by page index, not by nextGid or prevGid, to deal with EHentai's old search rule
abstract class OldBasePageLogic extends BasePageLogic {
  @override
  OldBasePageState get state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  bool get canLoadMorePages => state.nextPageIndexToLoad != null;

  @override
  void recomputeLoadingStateAfterFilterChange() {
    if (state.loadingState == LoadingState.loading) {
      return;
    }
    if (state.pageCount == 0 || (state.rawGalleries.isEmpty && state.nextPageIndexToLoad == null)) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }
  }

  /// pull-down
  @override
  Future<void> handlePullDown() async {
    if (state.prevPageIndexToLoad == null) {
      return handleRefresh();
    }

    return loadBefore();
  }

  /// clear current data first, then refresh
  @override
  Future<void> handleClearAndRefresh() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    state.loadingState = LoadingState.loading;

    resetContentFilterState();
    state.prevPageIndexToLoad = null;
    state.nextPageIndexToLoad = 0;
    state.pageCount = -1;

    jump2Top();

    updateSafely();

    loadMore(checkLoadingState: false);
  }

  /// not clear current data before refresh
  /// updateId is for subclass to override
  @override
  Future<void> handleRefresh({String? updateId}) async {
    if (state.refreshState == LoadingState.loading) {
      return;
    }

    state.refreshState = LoadingState.loading;
    updateSafely([refreshStateId]);

    final int requestGeneration = bumpContentFilterGeneration();

    List<dynamic> galleriesAndPageInfo;
    try {
      galleriesAndPageInfo = await getGalleriesAndPageInfoByPage(0);
    } on DioException catch (e) {
      log.error('refreshGalleryFailed'.tr, e.errorMsg);
      showErrorSnack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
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

    if (isClosed || requestGeneration != contentFilterGeneration) {
      state.refreshState = LoadingState.idle;
      return;
    }

    List<Gallery> galleries = await super.postHandleNewGalleries(galleriesAndPageInfo[0], cleanDuplicate: false);
    if (isClosed || requestGeneration != contentFilterGeneration) {
      state.refreshState = LoadingState.idle;
      return;
    }

    state.rawGalleries = List<Gallery>.from(galleries);
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    state.nextPageIndexToLoad = galleriesAndPageInfo[3];
    state.galleryCollectionKey = Key(newUUID());
    state.contentFilterPausedOnEmptyPages = false;

    ContentFilterPartition partition = recomputeContentFilterFromRaw(preloadVisibleCovers: true);
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    bool hitExtraPageError = false;
    int extraPagesFetched = 0;
    int? prevPageIndex = 0;
    while (isContentFilterActive &&
        state.galleries.isEmpty &&
        state.nextPageIndexToLoad != null &&
        state.nextPageIndexToLoad != prevPageIndex &&
        extraPagesFetched < BasePageLogic.maxContentFilterAutoFetchExtraPages) {
      final int targetPageIndex = state.nextPageIndexToLoad!;
      prevPageIndex = targetPageIndex;
      extraPagesFetched++;

      List<dynamic> nextPageInfo;
      try {
        nextPageInfo = await getGalleriesAndPageInfoByPage(targetPageIndex);
      } on DioException catch (e) {
        log.error('refreshGalleryFailed'.tr, e.errorMsg);
        showErrorSnack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
        hitExtraPageError = true;
        break;
      } catch (e) {
        log.error('refreshGalleryFailed'.tr, e.toString());
        showErrorSnack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
        hitExtraPageError = true;
        break;
      }

      if (isClosed || requestGeneration != contentFilterGeneration) {
        state.refreshState = LoadingState.idle;
        return;
      }

      final List<Gallery> extraGalleries = await super.postHandleNewGalleries(nextPageInfo[0]);
      if (isClosed || requestGeneration != contentFilterGeneration) {
        state.refreshState = LoadingState.idle;
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(extraGalleries);
      state.pageCount = nextPageInfo[1];
      state.nextPageIndexToLoad = nextPageInfo[3];

      partition = recomputeContentFilterFromRaw();
      if (state.galleries.length > prevVisibleCount) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    state.refreshState = LoadingState.idle;
    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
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

  /// pull-down to load page before(after jumping to a certain page), after load, we must restore [state.downloadState]
  /// to [prevState] in case of [prevState] is [noMore]
  @override
  Future<void> loadBefore() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;
    final int requestGeneration = contentFilterGeneration;

    List<dynamic> galleriesAndPageInfo;
    try {
      galleriesAndPageInfo = await getGalleriesAndPageInfoByPage(state.prevPageIndexToLoad!);
    } on DioException catch (e) {
      log.error('getGalleriesFailed'.tr, e.errorMsg);
      showErrorSnack('getGalleriesFailed'.tr, e.errorMsg ?? '', isShort: true);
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

    if (isClosed || requestGeneration != contentFilterGeneration) {
      state.loadingState = prevState;
      return;
    }

    List<Gallery> galleries = await super.postHandleNewGalleries(galleriesAndPageInfo[0]);
    if (isClosed || requestGeneration != contentFilterGeneration) {
      state.loadingState = prevState;
      return;
    }

    final Set<String> prevVisibleUrls = state.galleries.map((g) => g.galleryUrl.url).toSet();
    state.rawGalleries.insertAll(0, galleries);
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];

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
  @override
  Future<void> loadMore({bool checkLoadingState = true}) async {
    if (checkLoadingState && state.loadingState == LoadingState.loading) {
      return;
    }
    if (state.nextPageIndexToLoad == null) {
      return;
    }

    final int requestGeneration = contentFilterGeneration;
    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;
    state.contentFilterPausedOnEmptyPages = false;

    if (state.galleries.isEmpty) {
      /// for [CenterStatusIndicator]
      updateSafely([bodyId]);
    } else if (prevState == LoadingState.error || prevState == LoadingState.noData) {
      /// for [LoadMoreIndicator]
      updateSafely([loadingStateId]);
    }

    int extraPagesFetched = 0;
    int totalAddedVisible = 0;
    bool hitExtraPageError = false;

    while (true) {
      final int? currentPageIndex = state.nextPageIndexToLoad;
      if (currentPageIndex == null) {
        break;
      }

      List<dynamic> galleriesAndPageInfo;
      try {
        galleriesAndPageInfo = await getGalleriesAndPageInfoByPage(currentPageIndex);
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

      if (isClosed || requestGeneration != contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      List<Gallery> galleries = await super.postHandleNewGalleries(galleriesAndPageInfo[0]);
      if (isClosed || requestGeneration != contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(galleries);
      state.pageCount = galleriesAndPageInfo[1];
      final int? fetchedNextPageIndex = galleriesAndPageInfo[3];
      state.nextPageIndexToLoad = fetchedNextPageIndex;

      final ContentFilterPartition partition = recomputeContentFilterFromRaw();
      final int addedVisible = max(0, state.galleries.length - prevVisibleCount);
      totalAddedVisible += addedVisible;
      if (addedVisible > 0) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      if (isContentFilterActive) {
        scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
      }

      final bool shouldAutoFetchNextPage = isContentFilterActive &&
          totalAddedVisible == 0 &&
          fetchedNextPageIndex != null &&
          fetchedNextPageIndex != currentPageIndex &&
          extraPagesFetched < BasePageLogic.maxContentFilterAutoFetchExtraPages;

      if (!shouldAutoFetchNextPage) {
        break;
      }

      extraPagesFetched++;
    }

    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
      if (isContentFilterActive && totalAddedVisible == 0) {
        state.contentFilterPausedOnEmptyPages = true;
      }
    }

    updateSafely();
  }

  Future<void> jumpPageByIndex(int pageIndex) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    resetContentFilterState();
    final int requestGeneration = contentFilterGeneration;
    state.loadingState = LoadingState.loading;
    updateSafely();
    if (state.scrollController.hasClients) {
      state.scrollController.jumpTo(0);
    }

    pageIndex = max(pageIndex, 0);
    pageIndex = min(pageIndex, state.pageCount - 1);
    state.prevPageIndexToLoad = null;
    state.nextPageIndexToLoad = 0;

    List<dynamic> galleriesAndPageInfo;
    try {
      galleriesAndPageInfo = await getGalleriesAndPageInfoByPage(pageIndex);
    } on DioException catch (e) {
      log.error('refreshGalleryFailed'.tr, e.errorMsg);
      showErrorSnack('refreshGalleryFailed'.tr, e.errorMsg ?? '', isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    } catch (e) {
      log.error('refreshGalleryFailed'.tr, e.toString());
      showErrorSnack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
      state.loadingState = LoadingState.error;
      updateSafely([loadingStateId]);
      return;
    }

    if (isClosed || requestGeneration != contentFilterGeneration) {
      if (!isClosed) {
        state.loadingState = LoadingState.idle;
        recomputeLoadingStateAfterFilterChange();
        updateSafely([loadingStateId]);
      }
      return;
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleriesAndPageInfo[0]);
    if (isClosed || requestGeneration != contentFilterGeneration) {
      if (!isClosed) {
        state.loadingState = LoadingState.idle;
        recomputeLoadingStateAfterFilterChange();
        updateSafely([loadingStateId]);
      }
      return;
    }

    state.rawGalleries = List<Gallery>.from(galleries);
    state.pageCount = galleriesAndPageInfo[1];
    state.prevPageIndexToLoad = galleriesAndPageInfo[2];
    state.nextPageIndexToLoad = galleriesAndPageInfo[3];

    ContentFilterPartition partition = recomputeContentFilterFromRaw(preloadVisibleCovers: true);
    if (isContentFilterActive) {
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    bool hitExtraPageError = false;
    int extraPagesFetched = 0;
    int? prevPageIndex = pageIndex;
    while (isContentFilterActive &&
        state.galleries.isEmpty &&
        state.nextPageIndexToLoad != null &&
        state.nextPageIndexToLoad != prevPageIndex &&
        extraPagesFetched < BasePageLogic.maxContentFilterAutoFetchExtraPages) {
      final int targetPageIndex = state.nextPageIndexToLoad!;
      prevPageIndex = targetPageIndex;
      extraPagesFetched++;

      List<dynamic> nextPageInfo;
      try {
        nextPageInfo = await getGalleriesAndPageInfoByPage(targetPageIndex);
      } catch (e) {
        log.error('refreshGalleryFailed'.tr, e.toString());
        showErrorSnack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
        hitExtraPageError = true;
        break;
      }

      if (isClosed || requestGeneration != contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final List<Gallery> extraGalleries = await postHandleNewGalleries(nextPageInfo[0]);
      if (isClosed || requestGeneration != contentFilterGeneration) {
        if (!isClosed) {
          state.loadingState = LoadingState.idle;
          recomputeLoadingStateAfterFilterChange();
          updateSafely([loadingStateId]);
        }
        return;
      }

      final int prevVisibleCount = state.galleries.length;
      state.rawGalleries.addAll(extraGalleries);
      state.pageCount = nextPageInfo[1];
      state.nextPageIndexToLoad = nextPageInfo[3];

      partition = recomputeContentFilterFromRaw();
      if (state.galleries.length > prevVisibleCount) {
        preloadCoversIfNeeded(state.galleries.sublist(prevVisibleCount));
      }
      scheduleFullColorProbes(partition.galleriesNeedingFullColorProbe, generation: requestGeneration);
    }

    if (hitExtraPageError) {
      state.loadingState = LoadingState.error;
    } else if (state.pageCount == 0) {
      state.loadingState = LoadingState.noData;
      state.nextPageIndexToLoad = 0;
    } else if (state.nextPageIndexToLoad == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
      if (isContentFilterActive && state.galleries.isEmpty) {
        state.contentFilterPausedOnEmptyPages = true;
      }
    }

    updateSafely();
  }

  @override
  Future<void> handleTapJumpButton() async {
    int? pageIndex = await Get.dialog(
      JumpPageDialog(
        totalPageNo: state.pageCount,
        currentNo: state.nextPageIndexToLoad ?? state.pageCount,
      ),
    );

    if (pageIndex != null) {
      jumpPageByIndex(pageIndex);
    }
  }

  Future<List<dynamic>> getGalleriesAndPageInfoByPage(int pageIndex);
}
