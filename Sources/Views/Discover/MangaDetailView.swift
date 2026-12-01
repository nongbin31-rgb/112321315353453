import SwiftUI

/// 漫画详情与章节列表页
public struct MangaDetailView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var localLibrary = LocalMangaLibraryManager.shared

    let manga: Manga

    @State private var resolvedManga: Manga?
    @State private var chapters: [MangaChapter] = []
    @State private var isLoading = false
    @State private var isOfflineFallback = false
    @State private var errorMessage: String?
    @State private var launchPayload: ReaderLaunchPayload?
    @State private var chapterToDelete: MangaChapter?
    @State private var showingDeleteMangaDownloadsAlert = false
    @State private var showingLocalVolumeImporter = false
    @State private var showingLocalMergeSheet = false
    @State private var localRenameTarget: LocalCollectionRenameTarget?
    @State private var volumeToDelete: LocalVolumeRecord?
    @State private var localCollectionNotice: String?
    @State private var localNoticeDismissTask: Task<Void, Never>?
    @AppStorage("keda_online_detail_chapter_descending_v1") private var isChapterListDescending = false
    @AppStorage("keda_local_detail_volume_descending_v1") private var isLocalVolumeDescending = false

    private var displayedChapters: [MangaChapter] {
        isChapterListDescending ? Array(chapters.reversed()) : chapters
    }

    private var currentLocalRecord: LocalMangaRecord? {
        let base = resolvedManga ?? manga
        guard base.sourceID == LocalMangaSource.sourceID || base.coverURL.hasPrefix("localmanga://") else {
            return nil
        }
        return localLibrary.record(for: base.id) ?? localLibrary.recordSnapshot(for: base.id)
    }

    private var currentManga: Manga {
        if let currentLocalRecord {
            return currentLocalRecord.toManga()
        }
        return resolvedManga ?? manga
    }

    private var isLocalManga: Bool {
        currentManga.sourceID == LocalMangaSource.sourceID
            || currentManga.coverURL.hasPrefix("localmanga://")
    }

    private var localVolumeCount: Int {
        currentLocalRecord?.volumeCount ?? 1
    }

    private var mergeableLocalRecords: [LocalMangaRecord] {
        localLibrary.records.filter { $0.id != currentManga.id }
    }

    private var isSaved: Bool {
        store.isInBookshelf(currentManga)
    }

    public var body: some View {
        detailContentWithNavigation
            .background {
                Color.clear
                    .sheet(isPresented: $showingLocalVolumeImporter) {
                        LocalMangaDocumentPicker(
                            onPick: { urls in
                                showingLocalVolumeImporter = false
                                handleAppendLocalVolumeFiles(urls)
                            },
                            onCancel: {
                                showingLocalVolumeImporter = false
                            }
                        )
                        .ignoresSafeArea()
                    }
            }
            .sheet(isPresented: $showingLocalMergeSheet) {
                LocalMangaMergePickerSheet(
                    currentRecordID: currentManga.id,
                    candidates: mergeableLocalRecords
                ) { selectedSourceIDs in
                    handleMergeLocalRecords(selectedSourceIDs)
                }
            }
            .sheet(item: $localRenameTarget) { target in
                LocalCollectionRenameSheet(
                    target: target,
                    onSaveCollectionTitle: { newTitle in
                        localLibrary.renameCollection(recordID: currentManga.id, newTitle: newTitle)
                        syncLocalDetailFromStore()
                        showLocalNotice("已更新合集标题")
                    },
                    onSaveVolumeLabel: { volume, customLabel in
                        localLibrary.renameVolume(in: currentManga.id, volumeID: volume.id, customLabel: customLabel)
                        syncLocalDetailFromStore()
                        showLocalNotice(customLabel == nil ? "已恢复自动卷标" : "已更新分册名称")
                    }
                )
            }
            .fullScreenCover(item: $launchPayload) { payload in
                ReaderView(
                    manga: currentManga,
                    chapters: payload.chapters,
                    initialChapter: payload.initialChapter,
                    initialPageIndex: payload.initialPageIndex,
                    initialPageOffsetRatio: payload.initialPageOffsetRatio
                )
                .environmentObject(store)
            }
            .alert(
                "从设备删除该分册？",
                isPresented: Binding(
                    get: { volumeToDelete != nil },
                    set: { if !$0 { volumeToDelete = nil } }
                )
            ) {
                Button("取消", role: .cancel) { volumeToDelete = nil }
                Button("彻底删除", role: .destructive) {
                    if let target = volumeToDelete {
                        if localLibrary.deleteVolumeFromCollection(recordID: currentManga.id, volumeID: target.id) {
                            syncLocalDetailFromStore()
                            showLocalNotice("已删除分册")
                        }
                    }
                    volumeToDelete = nil
                }
            } message: {
                Text("将永久删除「\(volumeToDelete?.title ?? "")」的本地漫画文件以释放存储空间，合集中的其余分册不受影响。")
            }
            .alert("删除该话离线缓存？", isPresented: Binding(
                get: { chapterToDelete != nil },
                set: { if !$0 { chapterToDelete = nil } }
            )) {
                Button("取消", role: .cancel) { chapterToDelete = nil }
                Button("删除", role: .destructive) {
                    if let target = chapterToDelete {
                        downloadManager.deleteChapter(mangaKey: currentManga.compositeKey, chapterID: target.id)
                        if isOfflineFallback {
                            chapters = downloadManager.offlineChapters(for: currentManga.compositeKey)
                        }
                    }
                    chapterToDelete = nil
                }
            } message: {
                Text("将移除「\(chapterToDelete?.title ?? "")」的本地离线图片并释放空间，阅读进度不受影响。")
            }
            .alert("清空本漫离线缓存？", isPresented: $showingDeleteMangaDownloadsAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    downloadManager.deleteManga(mangaKey: currentManga.compositeKey)
                    if isOfflineFallback {
                        chapters = []
                    }
                }
            } message: {
                Text("将删除《\(currentManga.title)》的所有已下载离线章节，释放设备存储空间。")
            }
    }

    private var detailContentWithNavigation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection

                if !currentManga.summary.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介")
                            .font(.headline)
                        Text(currentManga.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                }

                configCardsSection

                if isLocalManga, let localRecord = currentLocalRecord {
                    localVolumeGalleryView(for: localRecord)
                } else {
                    chaptersSection
                }
            }
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("漫画详情")
        .navigationBarTitleDisplayMode(.inline)
        .compatNavigationBarHidden(false)
        .modifier(LocalTrailingToolbarModifier(isEnabled: isLocalManga) {
            localTrailingPlusControl
        })
        .task {
            store.recordHistoryView(manga: currentManga)
            await loadChapters()
        }
        .onDisappear {
            localNoticeDismissTask?.cancel()
        }
    }

    @ViewBuilder
    private var localTrailingPlusControl: some View {
        if mergeableLocalRecords.isEmpty {
            Button {
                showingLocalVolumeImporter = true
            } label: {
                Image(systemName: "plus")
            }
            .disabled(localLibrary.isImporting)
            .accessibilityLabel("添加分册")
        } else {
            Menu {
                Button {
                    showingLocalVolumeImporter = true
                } label: {
                    Label("从文件添加新分册…", systemImage: "folder.badge.plus")
                }

                Button {
                    showingLocalMergeSheet = true
                } label: {
                    Label("合并已导入的本地漫画 (\(mergeableLocalRecords.count))…", systemImage: "rectangle.stack.badge.plus")
                }

                Divider()

                Button {
                    localRenameTarget = .collectionTitle(currentTitle: currentManga.title)
                } label: {
                    Label("修改合集标题…", systemImage: "pencil")
                }
            } label: {
                Image(systemName: "plus")
            }
            .disabled(localLibrary.isImporting)
            .accessibilityLabel("添加分册或合并合集")
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 16) {
            AsyncMangaCoverView(
                urlString: currentManga.coverURL,
                headers: currentManga.coverHeaders,
                cornerRadius: 12
            )
                .frame(width: 118, height: 168)
                .shadow(color: .black.opacity(0.14), radius: 8, y: 4)

            VStack(alignment: .leading, spacing: 6) {
                Text(currentManga.title)
                    .font(.title3.weight(.bold))
                    .lineLimit(3)

                let displayAuthor = currentManga.displayAuthor
                if !displayAuthor.isEmpty {
                    let isSearchableAuthor = displayAuthor != "佚名" && displayAuthor != "绅士本"
                    if isSearchableAuthor {
                        NavigationLink(
                            destination: MangaSearchView(
                                initialQuery: displayAuthor,
                                initialSourceID: currentManga.sourceID,
                                suggestedTags: [],
                                autoSubmit: true
                            )
                        ) {
                            HStack(spacing: 4) {
                                Label(displayAuthor, systemImage: "person")
                                Image(systemName: "magnifyingglass")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Label(displayAuthor, systemImage: "person")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                let statusDescriptor = detailStatusDescriptor
                if !statusDescriptor.badgeText.isEmpty {
                    mangaStatusBadge(statusDescriptor)
                }

                let tags = cleanTags
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                NavigationLink(
                                    destination: MangaSearchView(
                                        initialQuery: tag,
                                        initialSourceID: currentManga.sourceID,
                                        suggestedTags: [],
                                        autoSubmit: true
                                    )
                                ) {
                                    mangaTagBadge(tag)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 10) {
                    Button {
                        if let target = store.resolveResumeTarget(
                            for: currentManga,
                            chapters: chapters,
                            allowRestartWhenCompleted: false
                        ) {
                            launchPayload = ReaderLaunchPayload(
                                chapters: chapters,
                                initialChapter: target.chapter,
                                initialPageIndex: target.pageIndex,
                                initialPageOffsetRatio: target.pageOffsetRatio
                            )
                        }
                    } label: {
                        Label(
                            store.progress(for: currentManga) == nil ? "开始阅读" : "继续阅读",
                            systemImage: "play.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chapters.isEmpty)

                    Button {
                        store.toggleBookshelf(currentManga)
                        if store.isInBookshelf(currentManga), !chapters.isEmpty {
                            store.syncBookshelfChapterMeta(
                                manga: currentManga,
                                chapters: chapters,
                                markUnreadIfIncreased: false
                            )
                        }
                    } label: {
                        Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSaved ? .orange : .accentColor)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var configCardsSection: some View {
        HStack(spacing: 10) {
            upscalerBanner
            readingModeBanner
        }
        .padding(.horizontal, 16)
    }

    private var upscalerBanner: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("画质超分")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(store.enableImageUpscaler ? store.upscalerConfig.model.displayName : "原图直出")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .insetCardStyle(cornerRadius: 12)
    }

    private var readingModeBanner: some View {
        let currentMode = store.layoutMode(for: currentManga)
        let category = store.detectedCategory(for: currentManga)
        let isCustomized = store.customLayoutMode(for: currentManga) != nil

        return Menu {
            ForEach(ReaderLayoutMode.allCases) { mode in
                Button {
                    store.setLayoutMode(mode, for: currentManga)
                } label: {
                    HStack {
                        Text(mode.displayName)
                        if currentMode == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            if isCustomized {
                Divider()
                Button("恢复智能识别") {
                    store.setLayoutMode(nil, for: currentManga)
                }
            }
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.blue.opacity(0.12))
                        .frame(width: 32, height: 32)
                    Image(
                        systemName: currentMode == .verticalWebtoon
                            ? "rectangle.portrait.and.arrow.forward"
                            : (currentMode == .pagedVertical ? "arrow.up.arrow.down" : "book.closed")
                    )
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.blue)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("阅读排版")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if isCustomized {
                            Text("自定")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        } else if store.autoDetectMangaLayout {
                            Text(category == .koreanWebtoon ? "韩漫" : (category == .japaneseManga ? "日漫" : "默认"))
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.green)
                        }
                    }
                    HStack(spacing: 2) {
                        Text(currentMode.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .insetCardStyle(cornerRadius: 12)
            .foregroundStyle(Color.primary)
        }
    }

    private var chaptersSection: some View {
        let mangaKey = currentManga.compositeKey
        let downloadedCount = downloadManager.downloadedCount(for: mangaKey)
        let activeCount = downloadManager.activeTaskCount(for: mangaKey)
        let allDownloaded = !chapters.isEmpty && chapters.allSatisfy {
            downloadManager.isDownloaded(mangaKey: mangaKey, chapterID: $0.id)
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(isLocalManga ? "\(localVolumeCount)册" : "章节列表 (\(chapters.count))")
                    .font(.headline)

                if !isLocalManga {
                    if isOfflineFallback {
                        Text("离线模式")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    } else if downloadedCount > 0 {
                        Text("已缓存 \(downloadedCount)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                }

                Spacer()

                if isLoading {
                    ProgressView()
                } else if !isLocalManga && !chapters.isEmpty {
                    if chapters.count > 1 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isChapterListDescending.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(isChapterListDescending ? "倒序" : "正序")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(isChapterListDescending ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                isChapterListDescending
                                    ? Color.accentColor.opacity(0.12)
                                    : Color(uiColor: .secondarySystemFill),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isChapterListDescending ? "当前倒序，点击切换为正序" : "当前正序，点击切换为倒序")
                    }

                    if !isLocalManga {
                        if activeCount > 0 {
                            Button {
                                downloadManager.cancelDownloads(for: mangaKey)
                            } label: {
                                Label("取消缓存 (\(activeCount))", systemImage: "stop.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else if allDownloaded {
                            Menu {
                                Button(role: .destructive) {
                                    showingDeleteMangaDownloadsAlert = true
                                } label: {
                                    Label("清空本漫离线缓存", systemImage: "trash")
                                }
                            } label: {
                                Label("已全本缓存", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        } else if !isOfflineFallback {
                            HStack(spacing: 6) {
                                if downloadedCount > 0 {
                                    Menu {
                                        Button(role: .destructive) {
                                            showingDeleteMangaDownloadsAlert = true
                                        } label: {
                                            Label("清空本漫离线缓存", systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Button {
                                    guard let adapter = store.adapter(for: currentManga.sourceID) else { return }
                                    downloadManager.enqueueBatch(
                                        manga: currentManga,
                                        chapters: chapters,
                                        adapter: adapter
                                    )
                                } label: {
                                    Label("缓存全部", systemImage: "arrow.down.circle")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            if let errorMessage {
                VStack(spacing: 8) {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("重新获取章节") {
                        Task { await loadChapters() }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else if !isLocalManga {
                LazyVStack(spacing: 8) {
                    ForEach(displayedChapters) { chapter in
                        let saved = store.progress(for: currentManga)
                        let isCurrent = saved?.chapterID == chapter.id
                        let isDownloaded = downloadManager.isDownloaded(mangaKey: mangaKey, chapterID: chapter.id)
                        let activeTask = downloadManager.taskInfo(mangaKey: mangaKey, chapterID: chapter.id)

                        HStack(spacing: 10) {
                            Button {
                                let shouldResumeInChapter = isCurrent && (saved?.isChapterFinished != true)
                                launchPayload = ReaderLaunchPayload(
                                    chapters: chapters,
                                    initialChapter: chapter,
                                    initialPageIndex: shouldResumeInChapter ? saved?.pageIndex : 0,
                                    initialPageOffsetRatio: shouldResumeInChapter ? saved?.pageOffsetRatio : nil
                                )
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chapter.title)
                                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if !chapter.updatedAt.isEmpty {
                                            Text(chapter.updatedAt)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    if isCurrent {
                                        Text("上次读到")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if !isLocalManga {
                                chapterDownloadActionButton(
                                    chapter: chapter,
                                    isDownloaded: isDownloaded,
                                    activeTask: activeTask
                                )
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .insetCardStyle(cornerRadius: 11)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func chapterDownloadActionButton(
        chapter: MangaChapter,
        isDownloaded: Bool,
        activeTask: ChapterDownloadTaskInfo?
    ) -> some View {
        let mangaKey = currentManga.compositeKey

        if isDownloaded {
            Button {
                chapterToDelete = chapter
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.green)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("已缓存，点击管理或删除")
        } else if let activeTask {
            switch activeTask.state {
            case .queued:
                Button {
                    downloadManager.cancelDownload(mangaKey: mangaKey, chapterID: chapter.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.caption)
                        Text("排队")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("排队中，点击取消")

            case .fetchingPages, .downloading:
                Button {
                    downloadManager.cancelDownload(mangaKey: mangaKey, chapterID: chapter.id)
                } label: {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .stroke(Color.accentColor.opacity(0.22), lineWidth: 2)
                                .frame(width: 18, height: 18)
                            Circle()
                                .trim(from: 0, to: max(0.08, activeTask.state.progressRatio))
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 18, height: 18)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.accentColor)
                                .frame(width: 5, height: 5)
                        }
                        Text(activeTask.state.shortStatusText)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("正在缓存，点击取消")

            case .failed:
                Button {
                    guard let adapter = store.adapter(for: currentManga.sourceID) else { return }
                    downloadManager.enqueue(manga: currentManga, chapter: chapter, adapter: adapter)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.arrow.circlepath")
                            .font(.caption)
                        Text("重试")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        } else if !isOfflineFallback {
            Button {
                guard let adapter = store.adapter(for: currentManga.sourceID) else { return }
                downloadManager.enqueue(manga: currentManga, chapter: chapter, adapter: adapter)
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("缓存该话")
        }
    }

    private func loadChapters() async {
        let cachedOffline = downloadManager.offlineChapters(for: manga.compositeKey)

        guard let adapter = store.adapter(for: manga.sourceID) else {
            if !cachedOffline.isEmpty {
                chapters = cachedOffline
                isOfflineFallback = true
                errorMessage = nil
            } else {
                errorMessage = "未找到对应在线图源"
            }
            return
        }
        isLoading = true
        errorMessage = nil
        isOfflineFallback = false
        defer { isLoading = false }

        do {
            let detail = try await adapter.fetchDetail(for: manga)
            resolvedManga = detail.manga
            chapters = detail.chapters
            isOfflineFallback = false
            store.syncBookshelfChapterMeta(
                manga: detail.manga,
                chapters: detail.chapters,
                markUnreadIfIncreased: false
            )
            store.recordHistoryView(manga: detail.manga)
        } catch {
            store.clearUnreadUpdateFlag(for: manga)
            if !cachedOffline.isEmpty {
                chapters = cachedOffline
                isOfflineFallback = true
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func localVolumeGalleryView(for localRecord: LocalMangaRecord) -> some View {
        LocalVolumeGallerySection(
            record: localRecord,
            savedProgress: store.progress(for: currentManga),
            isDescending: isLocalVolumeDescending,
            isImporting: localLibrary.isImporting,
            noticeMessage: localCollectionNotice,
            onToggleOrder: {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isLocalVolumeDescending.toggle()
                }
            },
            onSelectVolume: { volume in
                openLocalVolume(volume, in: localRecord)
            },
            onRequestAddFiles: {
                showingLocalVolumeImporter = true
            },
            onRenameVolume: { volume, defaultShortLabel in
                localRenameTarget = .volumeLabel(volume: volume, defaultShortLabel: defaultShortLabel)
            },
            onRenameCollection: {
                localRenameTarget = .collectionTitle(currentTitle: localRecord.title)
            },
            onSetCover: { volume in
                localLibrary.setCollectionCover(recordID: localRecord.id, volumeID: volume.id)
                syncLocalDetailFromStore()
                showLocalNotice("已设为合集主封面")
            },
            onMoveVolume: { volume, offset in
                withAnimation(.easeInOut(duration: 0.2)) {
                    localLibrary.moveVolume(in: localRecord.id, volumeID: volume.id, offset: offset)
                }
                syncLocalDetailFromStore()
            },
            onAutoSortVolumes: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    localLibrary.sortCollectionVolumesNaturally(recordID: localRecord.id)
                }
                syncLocalDetailFromStore()
                showLocalNotice("已按卷号重新排序")
            },
            onSplitVolume: { volume in
                let result = store.splitLocalVolumeToBookshelf(from: localRecord.id, volumeID: volume.id)
                if let updated = result.updatedCollection {
                    resolvedManga = updated.manga
                    chapters = updated.chapters
                }
                if result.standalone != nil {
                    showLocalNotice("已拆分为独立漫画并放入书架")
                }
            },
            onDeleteVolume: { volume in
                volumeToDelete = volume
            }
        )
    }

    private func openLocalVolume(_ volume: LocalVolumeRecord, in record: LocalMangaRecord) {
        let readerChapters = record.buildReaderChapters()
        guard !readerChapters.isEmpty else { return }
        if chapters != readerChapters {
            chapters = readerChapters
        }

        let volumeChapterIDs = Set(volume.chapterIDs)
        let saved = store.progress(for: currentManga)

        // 若点击的分册恰好是当前阅读中的分册且尚未读完，则精准恢复至上次页码与长图偏移
        if let saved,
           volumeChapterIDs.contains(saved.chapterID),
           !saved.isChapterFinished,
           let matchedChapter = readerChapters.first(where: { $0.id == saved.chapterID }) {
            launchPayload = ReaderLaunchPayload(
                chapters: readerChapters,
                initialChapter: matchedChapter,
                initialPageIndex: saved.pageIndex,
                initialPageOffsetRatio: saved.pageOffsetRatio
            )
            return
        }

        // 否则从该分册的第一章第 1 页开始阅读
        if let firstChapter = readerChapters.first(where: { volumeChapterIDs.contains($0.id) }) ?? readerChapters.first {
            launchPayload = ReaderLaunchPayload(
                chapters: readerChapters,
                initialChapter: firstChapter,
                initialPageIndex: 0,
                initialPageOffsetRatio: nil
            )
        }
    }

    private func handleAppendLocalVolumeFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let recordID = currentManga.id
        Task {
            let outcome = await store.appendFilesToLocalCollection(recordID: recordID, urls: urls)
            if let updatedManga = outcome.manga {
                resolvedManga = updatedManga
                chapters = outcome.chapters
            }
            if outcome.addedCount > 0 {
                if outcome.failedNames.isEmpty {
                    showLocalNotice("已添加 \(outcome.addedCount) 册并自动入柜")
                } else {
                    showLocalNotice("入柜 \(outcome.addedCount) 册，失败 \(outcome.failedNames.count) 个")
                }
            } else if let firstFail = outcome.failedNames.first {
                showLocalNotice("添加失败：\(firstFail)")
            }
        }
    }

    private func handleMergeLocalRecords(_ sourceIDs: [String]) {
        guard !sourceIDs.isEmpty else { return }
        let recordID = currentManga.id
        let outcome = store.mergeLocalRecordsIntoCollection(targetID: recordID, sourceIDs: sourceIDs)
        if let updatedManga = outcome.manga {
            resolvedManga = updatedManga
            chapters = outcome.chapters
        }
        if outcome.addedCount > 0 {
            showLocalNotice("已合并 \(outcome.addedCount) 册并自动排序")
        }
    }

    private func syncLocalDetailFromStore() {
        if let synced = store.refreshLocalCollectionState(recordID: currentManga.id) {
            resolvedManga = synced.manga
            chapters = synced.chapters
        }
    }

    private func showLocalNotice(_ message: String) {
        localNoticeDismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            localCollectionNotice = message
        }
        localNoticeDismissTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    localCollectionNotice = nil
                }
            }
        }
    }

    private var cleanTags: [String] {
        MangaSerialStatusHelper.sanitizeTags(currentManga.tags)
    }

    private var detailStatusDescriptor: MangaDetailStatusDescriptor {
        if isLocalManga {
            let badge = localVolumeCount > 1
                ? "单行本合集 · 共 \(localVolumeCount) 册"
                : "单行本 · 共 1 册"
            return MangaDetailStatusDescriptor(badgeText: badge, statusKind: .singleVolume)
        }
        return MangaSerialStatusHelper.resolveDetailStatus(
            manga: currentManga,
            chapters: chapters,
            category: store.detectedCategory(for: currentManga)
        )
    }

    private func statusBadgeColor(for kind: MangaDetailStatusDescriptor.StatusKind) -> Color {
        switch kind {
        case .ongoing:
            return .green
        case .completed:
            return .orange
        case .singleVolume:
            return Color(red: 0.38, green: 0.45, blue: 0.95)
        case .general:
            return .accentColor
        }
    }

    @ViewBuilder
    private func mangaStatusBadge(_ descriptor: MangaDetailStatusDescriptor) -> some View {
        let color = statusBadgeColor(for: descriptor.statusKind)

        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(descriptor.badgeText)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
        .animation(.easeInOut(duration: 0.2), value: descriptor.badgeText)
    }

    @ViewBuilder
    private func mangaTagBadge(_ tag: String) -> some View {
        Text(tag)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

private struct ReaderLaunchPayload: Identifiable {
    let id = UUID()
    let chapters: [MangaChapter]
    let initialChapter: MangaChapter
    let initialPageIndex: Int?
    let initialPageOffsetRatio: Double?
}

private struct InsetCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(
                        color: colorScheme == .dark
                            ? Color.black.opacity(0.35)
                            : Color.black.opacity(0.045),
                        radius: colorScheme == .dark ? 3 : 5,
                        x: 0,
                        y: colorScheme == .dark ? 1.5 : 2
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        colorScheme == .dark
                            ? Color.white.opacity(0.08)
                            : Color.black.opacity(0.05),
                        lineWidth: 0.8
                    )
            )
    }
}

private struct LocalTrailingToolbarModifier<TrailingContent: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let trailingContent: () -> TrailingContent

    func body(content: Content) -> some View {
        if isEnabled {
            content.toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    trailingContent()
                }
            }
        } else {
            content
        }
    }
}

private extension View {
    func insetCardStyle(cornerRadius: CGFloat = 12) -> some View {
        modifier(InsetCardModifier(cornerRadius: cornerRadius))
    }
}
