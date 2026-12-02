import SwiftUI

/// 本地单行本分册阅读状态
public enum LocalVolumeReadStatus: Equatable {
    case inCabinet
    case reading(currentPage: Int, totalPages: Int)
    case completed

    var badgeTitle: String {
        switch self {
        case .inCabinet:
            return "已入柜"
        case .reading:
            return "阅读中"
        case .completed:
            return "已读完"
        }
    }

    func dotColor(for theme: AppVisualTheme) -> Color {
        switch self {
        case .inCabinet:
            return Color(red: 0.16, green: 0.68, blue: 0.54)
        case .reading:
            return AppTheme.palette(for: theme).accent
        case .completed:
            return .green
        }
    }

    func subtitleText(for volume: LocalVolumeRecord) -> String {
        switch self {
        case .inCabinet:
            return "已入柜 · \(volume.pageCount)页"
        case let .reading(currentPage, totalPages):
            let total = max(totalPages, volume.pageCount, 1)
            let cur = min(max(currentPage + 1, 1), total)
            return "读至 \(cur)/\(total)页"
        case .completed:
            return "已读完 · \(volume.pageCount)页"
        }
    }
}

/// 重命名弹窗上下文（兼容 iOS 15+ 与 iOS 26）
public enum LocalCollectionRenameTarget: Identifiable {
    case collectionTitle(currentTitle: String)
    case volumeLabel(volume: LocalVolumeRecord, defaultShortLabel: String)

    public var id: String {
        switch self {
        case .collectionTitle:
            return "collection_title"
        case let .volumeLabel(volume, _):
            return "volume_\(volume.id)"
        }
    }
}

/// 本地漫画单行本分册画廊展台（3 列封面卡片网格）
public struct LocalVolumeGallerySection: View {
    @Environment(\.appVisualTheme) private var visualTheme

    public let record: LocalMangaRecord
    public let savedProgress: ReadingProgress?
    public let isDescending: Bool
    public let isImporting: Bool
    public let noticeMessage: String?

    public let onToggleOrder: () -> Void
    public let onSelectVolume: (LocalVolumeRecord) -> Void
    public let onRequestAddFiles: () -> Void
    public let onRenameVolume: (LocalVolumeRecord, String) -> Void
    public let onRenameCollection: () -> Void
    public let onSetCover: (LocalVolumeRecord) -> Void
    public let onMoveVolume: (LocalVolumeRecord, Int) -> Void
    public let onAutoSortVolumes: () -> Void
    public let onSplitVolume: (LocalVolumeRecord) -> Void
    public let onDeleteVolume: (LocalVolumeRecord) -> Void

    private let columns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 10),
        count: 3
    )

    private var orderedIndexedVolumes: [(index: Int, volume: LocalVolumeRecord)] {
        let base = Array(record.resolvedVolumes.enumerated()).map { ($0.offset, $0.element) }
        return isDescending ? Array(base.reversed()) : base
    }

    private var activeVolumeIndex: Int? {
        guard let savedProgress else { return nil }
        return record.resolvedVolumes.firstIndex { vol in
            vol.chapterIDs.contains(savedProgress.chapterID)
        }
    }

    private func status(for volume: LocalVolumeRecord, at naturalIndex: Int) -> LocalVolumeReadStatus {
        guard let savedProgress, let activeIdx = activeVolumeIndex else {
            return .inCabinet
        }
        if savedProgress.isManuallyMarkedCompleted {
            return .completed
        }
        if naturalIndex < activeIdx {
            return .completed
        }
        if naturalIndex == activeIdx {
            let lastChID = volume.chapterIDs.last
            if savedProgress.isChapterFinished && savedProgress.chapterID == lastChID {
                return .completed
            }
            return .reading(
                currentPage: savedProgress.pageIndex,
                totalPages: max(savedProgress.totalPages ?? 0, volume.pageCount)
            )
        }
        return .inCabinet
    }

    private var completedCount: Int {
        record.resolvedVolumes.enumerated().filter { idx, vol in
            status(for: vol, at: idx) == .completed
        }.count
    }

    public var body: some View {
        let volumes = record.resolvedVolumes
        let palette = AppTheme.palette(for: visualTheme)

        VStack(alignment: .leading, spacing: 10) {
            if palette.isArchive {
                HStack(spacing: 8) {
                    ArchiveCodeLabel("02 / VOLUME CABINET")
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: 0.7)
                    Rectangle()
                        .fill(palette.ink)
                        .frame(width: 3, height: 3)
                }
                .padding(.horizontal, 16)
                .accessibilityHidden(true)
            }

            // 顶部标题栏：x册 + 交互提示 / 排序切换
            HStack(spacing: 8) {
                Text("\(volumes.count)册")
                    .font(.headline)
                    .foregroundStyle(palette.ink)

                if volumes.count > 1 && completedCount > 0 {
                    Text("已读 \(completedCount)/\(volumes.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }

                Spacer()

                if isImporting {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.78)
                        Text("正在入柜…")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("短按阅读 · 长按管理")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if volumes.count > 1 {
                        Button(action: onToggleOrder) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(isDescending ? "倒序" : "正序")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(isDescending ? palette.accent : palette.muted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .themeChipBackground(isSelected: isDescending, subtleSelection: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)

            // 状态小圆点图例条（复刻单行本画廊展台风格）
            HStack(spacing: 12) {
                legendItem(color: Color(red: 0.16, green: 0.68, blue: 0.54), title: "已入柜")
                legendItem(color: palette.accent, title: "阅读中")
                legendItem(color: .green, title: "已读完")

                Spacer()

                if let noticeMessage, !noticeMessage.isEmpty {
                    Text(noticeMessage)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)

            // 3 列单行本封面卡片网格
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(orderedIndexedVolumes, id: \.volume.id) { pair in
                    let naturalIndex = pair.index
                    let vol = pair.volume
                    let volStatus = status(for: vol, at: naturalIndex)
                    let shortLabel = LocalVolumeNaming.shortDisplayLabel(for: vol, index: naturalIndex)
                    let isCurrentCover = record.resolvedCoverVolumeID == vol.id

                    LocalVolumeGalleryCard(
                        volume: vol,
                        shortLabel: shortLabel,
                        status: volStatus
                    ) {
                        onSelectVolume(vol)
                    }
                    .contextMenu {
                        Button {
                            onSelectVolume(vol)
                        } label: {
                            Label(
                                isReading(volStatus) ? "继续阅读 \(shortLabel)" : "阅读 \(shortLabel)",
                                systemImage: "book.fill"
                            )
                        }

                        Button {
                            onRenameVolume(vol, shortLabel)
                        } label: {
                            Label("重命名分册…", systemImage: "pencil")
                        }

                        Button {
                            onRenameCollection()
                        } label: {
                            Label("修改合集标题…", systemImage: "character.cursor.ibeam")
                        }

                        if volumes.count > 1 {
                            Button {
                                onSetCover(vol)
                            } label: {
                                Label(
                                    isCurrentCover ? "当前已是合集封面" : "设为合集主封面",
                                    systemImage: isCurrentCover ? "checkmark.circle.fill" : "photo"
                                )
                            }
                            .disabled(isCurrentCover)

                            Divider()

                            if naturalIndex > 0 {
                                Button {
                                    onMoveVolume(vol, -1)
                                } label: {
                                    Label("前移一册", systemImage: "arrow.left")
                                }
                            }

                            if naturalIndex < volumes.count - 1 {
                                Button {
                                    onMoveVolume(vol, 1)
                                } label: {
                                    Label("后移一册", systemImage: "arrow.right")
                                }
                            }

                            Button {
                                onAutoSortVolumes()
                            } label: {
                                Label("按卷号自动排序", systemImage: "arrow.up.arrow.down.square")
                            }

                            Divider()

                            Button {
                                onSplitVolume(vol)
                            } label: {
                                Label("拆分为独立漫画", systemImage: "rectangle.portrait.and.arrow.right")
                            }

                            Button(role: .destructive) {
                                onDeleteVolume(vol)
                            } label: {
                                Label("从设备删除该册", systemImage: "trash")
                            }
                        } else {
                            Divider()

                            Button {
                                onRequestAddFiles()
                            } label: {
                                Label("添加其他分册…", systemImage: "plus.circle")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func isReading(_ status: LocalVolumeReadStatus) -> Bool {
        if case .reading = status { return true }
        return false
    }

    private func legendItem(color: Color, title: String) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

/// 单张本地单行本分册卡片（上半部封面 + 左上角状态胶囊 + 下半部卷名与副标）
private struct LocalVolumeGalleryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appVisualTheme) private var visualTheme

    let volume: LocalVolumeRecord
    let shortLabel: String
    let status: LocalVolumeReadStatus
    let onTap: () -> Void

    private var palette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var borderColor: Color {
        if palette.isArchive {
            switch status {
            case .reading:
                return palette.ink.opacity(0.68)
            case .completed:
                return Color.green.opacity(colorScheme == .dark ? 0.45 : 0.38)
            case .inCabinet:
                return palette.hairline
            }
        }
        switch status {
        case .reading:
            return Color.accentColor.opacity(colorScheme == .dark ? 0.72 : 0.62)
        case .completed:
            return Color.green.opacity(colorScheme == .dark ? 0.45 : 0.38)
        case .inCabinet:
            return colorScheme == .dark
                ? Color.white.opacity(0.11)
                : Color(red: 0.20, green: 0.68, blue: 0.56).opacity(0.32)
        }
    }

    private var borderWidth: CGFloat {
        if case .reading = status { return palette.isArchive ? 1.3 : 1.5 }
        return palette.isArchive ? 0.8 : 1.0
    }

    var body: some View {
        let cardRadius = palette.resolvedPanelRadius(defaultRadius: 12)
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 0) {
                // 上半部：标准单行本封面比例 + 左上角状态胶囊
                Color.clear
                    .aspectRatio(0.71, contentMode: .fit)
                    .overlay {
                        AsyncMangaCoverView(
                            urlString: volume.coverURLString,
                            headers: [:],
                            cornerRadius: 0
                        )
                    }
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        statusBadge
                            .padding(6)
                    }

                // 下半部：卷名与页数/阅读进度
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(shortLabel)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    Text(status.subtitleText(for: volume))
                        .font(.system(size: 10.5, weight: isReading ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isReading ? palette.accent : palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 8.5)
                .padding(.top, 7)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface)
            }
            .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: borderWidth)
            )
            .shadow(
                color: palette.isArchive
                    ? Color.clear
                    : (colorScheme == .dark
                        ? Color.black.opacity(0.30)
                        : Color.black.opacity(0.045)),
                radius: 4,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(.plain)
    }

    private var isReading: Bool {
        if case .reading = status { return true }
        return false
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(status.dotColor(for: visualTheme))
                .frame(width: 5.5, height: 5.5)
            Text(status.badgeTitle)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(
                    colorScheme == .dark
                        ? Color.white.opacity(0.92)
                        : Color.black.opacity(0.82)
                )
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(
                    colorScheme == .dark
                        ? Color.black.opacity(0.72)
                        : Color.white.opacity(0.92)
                )
        )
        .shadow(color: .black.opacity(0.12), radius: 2, x: 0, y: 1)
    }
}

/// 合并已导入本地漫画的选择面板
public struct LocalMangaMergePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let currentRecordID: String
    public let candidates: [LocalMangaRecord]
    public let onConfirmMerge: ([String]) -> Void

    @State private var searchText = ""
    @State private var selectedIDs: Set<String> = []

    private var filteredCandidates: [LocalMangaRecord] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return candidates }
        return candidates.filter {
            $0.title.localizedCaseInsensitiveContains(kw)
                || ($0.author?.localizedCaseInsensitiveContains(kw) == true)
        }
    }

    private var allFilteredSelected: Bool {
        !filteredCandidates.isEmpty && filteredCandidates.allSatisfy { selectedIDs.contains($0.id) }
    }

    public var body: some View {
        CompatNavigationContainer {
            VStack(spacing: 0) {
                if candidates.count > 4 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("筛选本地漫画名称…", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if filteredCandidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 34))
                            .foregroundStyle(.tertiary)
                        Text("未找到可合并的本地漫画")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(filteredCandidates) { item in
                                let isSelected = selectedIDs.contains(item.id)
                                Button {
                                    if isSelected {
                                        selectedIDs.remove(item.id)
                                    } else {
                                        selectedIDs.insert(item.id)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20, weight: .semibold))
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))

                                        AsyncMangaCoverView(
                                            urlString: LocalMangaLibraryManager.coverURLString(for: item.resolvedCoverVolumeID),
                                            headers: [:],
                                            cornerRadius: 6
                                        )
                                        .frame(width: 42, height: 58)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)

                                            Text("\(item.volumeCount)册 · \(item.pageCount)页 · \(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file))")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            HStack {
                                Text("选择要并入当前合集的漫画（\(filteredCandidates.count)）")
                                Spacer()
                                Button(allFilteredSelected ? "取消全选" : "全选") {
                                    if allFilteredSelected {
                                        for item in filteredCandidates {
                                            selectedIDs.remove(item.id)
                                        }
                                    } else {
                                        for item in filteredCandidates {
                                            selectedIDs.insert(item.id)
                                        }
                                    }
                                }
                                .font(.caption.weight(.semibold))
                            }
                        } footer: {
                            Text("合并后将自动按卷号排序归入当前合集，无需重复占用存储空间；随时可长按分册卡片重新拆分为独立漫画。")
                        }
                    }
                }
            }
            .compatTopScrollEdgeSoftEffect()
            .navigationTitle("合并已导入漫画")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("合并\(selectedIDs.isEmpty ? "" : "(\(selectedIDs.count))")") {
                        let ids = Array(selectedIDs)
                        dismiss()
                        onConfirmMerge(ids)
                    }
                    .disabled(selectedIDs.isEmpty)
                }
            }
        }
    }
}

/// 分册卷标与合集标题重命名面板（全版本 iOS 兼容）
public struct LocalCollectionRenameSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let target: LocalCollectionRenameTarget
    public let onSaveCollectionTitle: (String) -> Void
    public let onSaveVolumeLabel: (LocalVolumeRecord, String?) -> Void

    @State private var inputText: String

    public init(
        target: LocalCollectionRenameTarget,
        onSaveCollectionTitle: @escaping (String) -> Void,
        onSaveVolumeLabel: @escaping (LocalVolumeRecord, String?) -> Void
    ) {
        self.target = target
        self.onSaveCollectionTitle = onSaveCollectionTitle
        self.onSaveVolumeLabel = onSaveVolumeLabel
        switch target {
        case let .collectionTitle(currentTitle):
            _inputText = State(initialValue: currentTitle)
        case let .volumeLabel(volume, defaultShortLabel):
            _inputText = State(initialValue: volume.customLabel ?? defaultShortLabel)
        }
    }

    public var body: some View {
        CompatNavigationContainer {
            Form {
                switch target {
                case .collectionTitle:
                    Section {
                        TextField("输入合集标题（如：孤高之人）", text: $inputText)
                    } header: {
                        Text("合集主标题")
                    } footer: {
                        Text("修改后将同步更新详情页与书架上的合集名称。")
                    }

                case let .volumeLabel(volume, _):
                    Section {
                        TextField("输入分册名称（如：第 1 卷 / 番外篇）", text: $inputText)
                    } header: {
                        Text("分册卡片标题")
                    } footer: {
                        Text("原始文件名：\(volume.title)")
                    }

                    if volume.customLabel != nil {
                        Section {
                            Button("恢复自动识别卷标") {
                                dismiss()
                                onSaveVolumeLabel(volume, nil)
                            }
                        }
                    }
                }
            }
            .navigationTitle(isCollectionTitle ? "修改合集标题" : "重命名分册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                        switch target {
                        case .collectionTitle:
                            if !trimmed.isEmpty {
                                onSaveCollectionTitle(trimmed)
                            }
                        case let .volumeLabel(volume, _):
                            onSaveVolumeLabel(volume, trimmed.isEmpty ? nil : trimmed)
                        }
                    }
                    .disabled(isCollectionTitle && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var isCollectionTitle: Bool {
        if case .collectionTitle = target { return true }
        return false
    }
}
