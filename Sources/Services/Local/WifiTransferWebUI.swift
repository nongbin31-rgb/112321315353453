import Foundation

/// FirstLove 局域网 WiFi 传书专属单页 Web 前端（零外部 CDN 依赖，离线局域网秒开，支持深浅色自适应）
enum WifiTransferWebUI {
    static let htmlData: Data = Data(htmlString.utf8)

    private static let htmlString: String = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover">
<title>FirstLove · 局域网漫画书库</title>
<style>
:root {
    --bg: #f5f6fa;
    --bg-elevated: rgba(255, 255, 255, 0.86);
    --card: #ffffff;
    --card-hover: #fcfdff;
    --text: #14161f;
    --text-secondary: #646b7d;
    --text-muted: #939ab0;
    --border: rgba(20, 22, 31, 0.08);
    --border-strong: rgba(20, 22, 31, 0.15);
    --accent: #4f6ef7;
    --accent-hover: #3b5be8;
    --accent-soft: rgba(79, 110, 247, 0.11);
    --success: #18a96b;
    --success-soft: rgba(24, 169, 107, 0.12);
    --danger: #e5484d;
    --danger-soft: rgba(229, 72, 77, 0.11);
    --shadow-sm: 0 2px 10px rgba(15, 20, 38, 0.04);
    --shadow-md: 0 12px 32px rgba(15, 20, 38, 0.08);
    --shadow-lg: 0 24px 60px rgba(15, 20, 38, 0.16);
    --radius-lg: 20px;
    --radius-md: 14px;
    --radius-sm: 10px;
}

[data-theme="dark"] {
    --bg: #0d0f15;
    --bg-elevated: rgba(24, 27, 38, 0.84);
    --card: #171a24;
    --card-hover: #1d212e;
    --text: #f3f5fb;
    --text-secondary: #9ba3b8;
    --text-muted: #687086;
    --border: rgba(255, 255, 255, 0.08);
    --border-strong: rgba(255, 255, 255, 0.16);
    --accent: #6884ff;
    --accent-hover: #8098ff;
    --accent-soft: rgba(104, 132, 255, 0.16);
    --success: #2cc982;
    --success-soft: rgba(44, 201, 130, 0.16);
    --danger: #ff6369;
    --danger-soft: rgba(255, 99, 105, 0.16);
    --shadow-sm: 0 2px 12px rgba(0, 0, 0, 0.28);
    --shadow-md: 0 14px 36px rgba(0, 0, 0, 0.42);
    --shadow-lg: 0 28px 68px rgba(0, 0, 0, 0.62);
}

* { box-sizing: border-box; margin: 0; padding: 0; }

body {
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif;
    background: var(--bg);
    color: var(--text);
    line-height: 1.5;
    min-height: 100vh;
    -webkit-font-smoothing: antialiased;
    transition: background 0.25s ease, color 0.25s ease;
}

/* 顶部毛玻璃导航 */
.topbar {
    position: sticky;
    top: 0;
    z-index: 40;
    backdrop-filter: blur(20px) saturate(180%);
    -webkit-backdrop-filter: blur(20px) saturate(180%);
    background: var(--bg-elevated);
    border-bottom: 1px solid var(--border);
}
.topbar-inner {
    max-width: 1240px;
    margin: 0 auto;
    padding: 14px 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 16px;
    flex-wrap: wrap;
}
.brand {
    display: flex;
    align-items: center;
    gap: 12px;
}
.brand-logo {
    width: 38px;
    height: 38px;
    border-radius: 11px;
    background: linear-gradient(135deg, var(--accent), #8b5cf6);
    display: flex;
    align-items: center;
    justify-content: center;
    color: #fff;
    font-weight: 800;
    font-size: 18px;
    box-shadow: 0 6px 16px rgba(79, 110, 247, 0.32);
}
.brand-title {
    font-size: 18px;
    font-weight: 700;
    letter-spacing: -0.2px;
}
.brand-sub {
    font-size: 12px;
    color: var(--text-secondary);
    display: flex;
    align-items: center;
    gap: 6px;
}
.status-dot {
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: var(--success);
    box-shadow: 0 0 0 4px var(--success-soft);
}
.topbar-right {
    display: flex;
    align-items: center;
    gap: 10px;
}
.stat-pill {
    padding: 6px 13px;
    border-radius: 999px;
    background: var(--card);
    border: 1px solid var(--border);
    font-size: 13px;
    font-weight: 600;
    color: var(--text-secondary);
    font-variant-numeric: tabular-nums;
}
.icon-button {
    height: 36px;
    padding: 0 12px;
    border-radius: 999px;
    border: 1px solid var(--border);
    background: var(--card);
    color: var(--text);
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    transition: all 0.18s ease;
}
.icon-button:hover {
    border-color: var(--border-strong);
    transform: translateY(-1px);
}

.main-wrap {
    max-width: 1240px;
    margin: 0 auto;
    padding: 26px 24px 72px;
}

/* 智能拖拽上传舱 */
.upload-hero {
    background: var(--card);
    border: 2px dashed var(--border-strong);
    border-radius: var(--radius-lg);
    padding: 32px 24px;
    text-align: center;
    box-shadow: var(--shadow-sm);
    transition: all 0.22s ease;
    position: relative;
    overflow: hidden;
}
.upload-hero.drag-active {
    border-color: var(--accent);
    background: var(--accent-soft);
    transform: scale(1.006);
}
.upload-icon-circle {
    width: 58px;
    height: 58px;
    border-radius: 18px;
    background: var(--accent-soft);
    color: var(--accent);
    margin: 0 auto 14px;
    display: flex;
    align-items: center;
    justify-content: center;
}
.upload-hero h2 {
    font-size: 20px;
    font-weight: 700;
    margin-bottom: 6px;
}
.upload-hero p {
    font-size: 13.5px;
    color: var(--text-secondary);
    max-width: 680px;
    margin: 0 auto 20px;
}
.upload-actions {
    display: flex;
    justify-content: center;
    gap: 12px;
    flex-wrap: wrap;
    margin-bottom: 16px;
}
.btn {
    padding: 10px 20px;
    border-radius: 12px;
    border: 1px solid transparent;
    font-size: 14px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 8px;
    transition: all 0.18s ease;
}
.btn:disabled {
    opacity: 0.55;
    cursor: not-allowed;
    transform: none !important;
}
.btn-primary {
    background: var(--accent);
    color: #fff;
    box-shadow: 0 6px 18px rgba(79, 110, 247, 0.26);
}
.btn-primary:hover { background: var(--accent-hover); transform: translateY(-1px); }
.btn-secondary {
    background: var(--accent-soft);
    color: var(--accent);
}
.btn-secondary:hover { filter: brightness(0.96); transform: translateY(-1px); }
.btn-ghost {
    background: var(--card);
    border-color: var(--border);
    color: var(--text);
}
.btn-ghost:hover { border-color: var(--border-strong); }
.btn-danger {
    background: var(--danger-soft);
    color: var(--danger);
}
.btn-danger:hover { filter: brightness(0.95); }

.upload-options {
    display: inline-flex;
    align-items: center;
    gap: 12px;
    flex-wrap: wrap;
    justify-content: center;
    padding: 10px 16px;
    border-radius: 12px;
    background: var(--bg);
    font-size: 13px;
    color: var(--text-secondary);
}
.checkbox-label {
    display: inline-flex;
    align-items: center;
    gap: 7px;
    cursor: pointer;
    user-select: none;
    font-weight: 500;
    color: var(--text);
}
.checkbox-label input {
    width: 16px;
    height: 16px;
    accent-color: var(--accent);
}
.inline-input {
    padding: 6px 11px;
    border-radius: 8px;
    border: 1px solid var(--border-strong);
    background: var(--card);
    color: var(--text);
    font-size: 13px;
    width: 210px;
    outline: none;
}
.inline-input:focus { border-color: var(--accent); }

/* 实时传输进度面板 */
.transfer-panel {
    margin-top: 18px;
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    padding: 18px 20px;
    box-shadow: var(--shadow-sm);
    display: none;
}
.transfer-panel.visible { display: block; }
.transfer-header {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin-bottom: 10px;
    gap: 12px;
    font-size: 14px;
    font-weight: 600;
}
.transfer-meta {
    font-size: 12.5px;
    color: var(--text-secondary);
    font-variant-numeric: tabular-nums;
}
.progress-track {
    width: 100%;
    height: 9px;
    border-radius: 999px;
    background: var(--bg);
    overflow: hidden;
    margin-bottom: 10px;
}
.progress-fill {
    height: 100%;
    width: 0%;
    border-radius: 999px;
    background: linear-gradient(90deg, var(--accent), #8b5cf6);
    transition: width 0.15s ease;
}
.transfer-sub {
    font-size: 12.5px;
    color: var(--text-secondary);
    display: flex;
    justify-content: space-between;
    gap: 8px;
}

/* 书库工具栏 */
.section-bar {
    margin-top: 32px;
    margin-bottom: 18px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 14px;
    flex-wrap: wrap;
}
.section-title {
    font-size: 19px;
    font-weight: 700;
    display: flex;
    align-items: center;
    gap: 8px;
}
.toolbar-controls {
    display: flex;
    align-items: center;
    gap: 10px;
    flex-wrap: wrap;
}
.search-box {
    padding: 8px 14px;
    border-radius: 10px;
    border: 1px solid var(--border);
    background: var(--card);
    color: var(--text);
    font-size: 13.5px;
    width: 230px;
    outline: none;
}
.search-box:focus { border-color: var(--accent); }
.select-box {
    padding: 8px 12px;
    border-radius: 10px;
    border: 1px solid var(--border);
    background: var(--card);
    color: var(--text);
    font-size: 13.5px;
    outline: none;
    cursor: pointer;
}

/* 漫画卡片网格 */
.manga-grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(215px, 1fr));
    gap: 20px;
}
.manga-card {
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 16px;
    overflow: hidden;
    box-shadow: var(--shadow-sm);
    display: flex;
    flex-direction: column;
    transition: transform 0.2s ease, box-shadow 0.2s ease, border-color 0.2s ease;
}
.manga-card:hover {
    transform: translateY(-3px);
    box-shadow: var(--shadow-md);
    border-color: var(--border-strong);
}
.cover-wrap {
    position: relative;
    width: 100%;
    aspect-ratio: 3 / 4.2;
    background: var(--bg);
    overflow: hidden;
    cursor: pointer;
}
.cover-wrap img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
    transition: transform 0.3s ease;
}
.manga-card:hover .cover-wrap img {
    transform: scale(1.03);
}
.badge-format {
    position: absolute;
    top: 10px;
    left: 10px;
    padding: 3px 8px;
    border-radius: 7px;
    font-size: 11px;
    font-weight: 700;
    background: rgba(16, 18, 27, 0.76);
    color: #fff;
    backdrop-filter: blur(8px);
}
.badge-volumes {
    position: absolute;
    top: 10px;
    right: 10px;
    padding: 3px 9px;
    border-radius: 999px;
    font-size: 11px;
    font-weight: 700;
    background: var(--accent);
    color: #fff;
    box-shadow: 0 4px 10px rgba(0, 0, 0, 0.25);
}
.card-body {
    padding: 13px 14px 14px;
    display: flex;
    flex-direction: column;
    flex: 1;
    gap: 6px;
}
.card-title {
    font-size: 14.5px;
    font-weight: 700;
    line-height: 1.38;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
    min-height: 40px;
}
.card-info {
    font-size: 12px;
    color: var(--text-secondary);
    font-variant-numeric: tabular-nums;
}
.card-actions {
    margin-top: auto;
    padding-top: 8px;
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    gap: 6px;
}
.mini-btn {
    padding: 6px 0;
    border-radius: 8px;
    border: 1px solid var(--border);
    background: var(--bg);
    color: var(--text-secondary);
    font-size: 12px;
    font-weight: 600;
    cursor: pointer;
    transition: all 0.15s ease;
    text-align: center;
}
.mini-btn:hover {
    color: var(--accent);
    border-color: var(--accent);
    background: var(--accent-soft);
}
.mini-btn.danger:hover {
    color: var(--danger);
    border-color: var(--danger);
    background: var(--danger-soft);
}

.empty-state {
    grid-column: 1 / -1;
    text-align: center;
    padding: 64px 20px;
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    color: var(--text-secondary);
}
.empty-state h3 {
    font-size: 17px;
    color: var(--text);
    margin-bottom: 6px;
}

/* 全屏拖拽遮罩 */
.drop-overlay {
    position: fixed;
    inset: 0;
    z-index: 90;
    background: rgba(79, 110, 247, 0.16);
    backdrop-filter: blur(8px);
    -webkit-backdrop-filter: blur(8px);
    border: 4px dashed var(--accent);
    display: none;
    align-items: center;
    justify-content: center;
    pointer-events: none;
}
.drop-overlay.active { display: flex; }
.drop-overlay-card {
    background: var(--card);
    padding: 28px 42px;
    border-radius: 22px;
    box-shadow: var(--shadow-lg);
    text-align: center;
}
.drop-overlay-card h3 { font-size: 20px; margin-top: 8px; }
.drop-overlay-card p { font-size: 13.5px; color: var(--text-secondary); margin-top: 4px; }

/* 模态弹窗（分册管理 / 重命名） */
.modal-backdrop {
    position: fixed;
    inset: 0;
    z-index: 80;
    background: rgba(8, 10, 18, 0.56);
    backdrop-filter: blur(6px);
    display: none;
    align-items: center;
    justify-content: center;
    padding: 20px;
}
.modal-backdrop.open { display: flex; }
.modal-dialog {
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 20px;
    width: min(680px, 100%);
    max-height: 84vh;
    box-shadow: var(--shadow-lg);
    display: flex;
    flex-direction: column;
    overflow: hidden;
}
.modal-header {
    padding: 18px 22px;
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
}
.modal-header h3 {
    font-size: 17px;
    font-weight: 700;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
}
.modal-body {
    padding: 18px 22px;
    overflow-y: auto;
    flex: 1;
}
.modal-footer {
    padding: 14px 22px;
    border-top: 1px solid var(--border);
    display: flex;
    justify-content: flex-end;
    gap: 10px;
    flex-wrap: wrap;
}
.vol-list {
    display: flex;
    flex-direction: column;
    gap: 10px;
}
.vol-row {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 10px 12px;
    border-radius: 12px;
    background: var(--bg);
    border: 1px solid var(--border);
}
.vol-thumb {
    width: 42px;
    height: 58px;
    border-radius: 6px;
    object-fit: cover;
    background: var(--card);
    flex-shrink: 0;
}
.vol-info {
    flex: 1;
    min-width: 0;
}
.vol-title {
    font-size: 14px;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
}
.vol-sub {
    font-size: 12px;
    color: var(--text-secondary);
}
.vol-btns {
    display: flex;
    gap: 6px;
    flex-shrink: 0;
}

/* Toast 通知 */
.toast-stack {
    position: fixed;
    bottom: 24px;
    right: 24px;
    z-index: 100;
    display: flex;
    flex-direction: column;
    gap: 10px;
    max-width: 360px;
}
.toast {
    padding: 12px 16px;
    border-radius: 12px;
    background: var(--card);
    border: 1px solid var(--border-strong);
    box-shadow: var(--shadow-md);
    font-size: 13.5px;
    font-weight: 500;
    display: flex;
    align-items: center;
    gap: 10px;
    animation: slideUp 0.22s ease;
}
.toast.success { border-left: 4px solid var(--success); }
.toast.error { border-left: 4px solid var(--danger); }
@keyframes slideUp {
    from { opacity: 0; transform: translateY(12px); }
    to { opacity: 1; transform: translateY(0); }
}

@media (max-width: 640px) {
    .topbar-inner { padding: 12px 16px; }
    .main-wrap { padding: 18px 16px 56px; }
    .manga-grid { grid-template-columns: repeat(auto-fill, minmax(156px, 1fr)); gap: 12px; }
    .search-box { width: 100%; }
}
</style>
</head>
<body>

<header class="topbar">
    <div class="topbar-inner">
        <div class="brand">
            <div class="brand-logo">F</div>
            <div>
                <div class="brand-title">FirstLove · WiFi 局域网书库</div>
                <div class="brand-sub">
                    <span class="status-dot"></span>
                    <span id="connStatusText">已连接至设备 · 实时同步书架</span>
                </div>
            </div>
        </div>
        <div class="topbar-right">
            <div class="stat-pill" id="libraryStatsPill">0 部 · 0 B</div>
            <button class="icon-button" id="refreshBtn" title="刷新书库">↻ 刷新</button>
            <button class="icon-button" id="themeToggleBtn" title="切换深浅色">◐ 主题</button>
        </div>
    </div>
</header>

<main class="main-wrap">
    <section class="upload-hero" id="uploadHero">
        <div class="upload-icon-circle">
            <svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
                <path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/>
                <polyline points="17 8 12 3 7 8"/>
                <line x1="12" y1="3" x2="12" y2="15"/>
            </svg>
        </div>
        <h2>拖拽漫画文件或整个文件夹到这里</h2>
        <p>支持 <strong>.cbz / .zip / .pdf / .epub</strong> 大文件分片直传；拖入<strong>多卷归档文件夹</strong>自动合并为合集；拖入<strong>散装图片文件夹</strong>自动无损封装为 CBZ 并入库。</p>

        <div class="upload-actions">
            <button class="btn btn-primary" id="pickFilesBtn">选择漫画文件</button>
            <button class="btn btn-secondary" id="pickFolderBtn">上传整个文件夹（合集 / 散图转 CBZ）</button>
            <input type="file" id="fileInput" multiple accept=".cbz,.zip,.pdf,.epub,image/*" style="display:none">
            <input type="file" id="folderInput" webkitdirectory directory multiple style="display:none">
            <input type="file" id="appendFilesInput" multiple accept=".cbz,.zip,.pdf,.epub,image/*" style="display:none">
            <input type="file" id="appendFolderInput" webkitdirectory directory multiple style="display:none">
        </div>

        <div class="upload-options">
            <label class="checkbox-label">
                <input type="checkbox" id="mergeCollectionCheck">
                <span>将本次多选的文件合并为同一部漫画合集</span>
            </label>
            <input type="text" class="inline-input" id="customCollectionTitle" placeholder="可选：指定合集名称（默认自动识别）" style="display:none">
        </div>
    </section>

    <section class="transfer-panel" id="transferPanel">
        <div class="transfer-header">
            <span id="transferTitle">准备上传...</span>
            <span class="transfer-meta" id="transferSpeed">0 MB/s · 0%</span>
        </div>
        <div class="progress-track">
            <div class="progress-fill" id="transferBar"></div>
        </div>
        <div class="transfer-sub">
            <span id="transferCurrentFile">-</span>
            <span id="transferCounter">0 / 0</span>
        </div>
    </section>

    <div class="section-bar">
        <div class="section-title">
            <span>本地漫画书架</span>
        </div>
        <div class="toolbar-controls">
            <input type="search" class="search-box" id="searchInput" placeholder="搜索书名或作者...">
            <select class="select-box" id="sortSelect">
                <option value="recent">按最新导入</option>
                <option value="title">按书名排序</option>
                <option value="size">按占用空间</option>
            </select>
        </div>
    </div>

    <section class="manga-grid" id="mangaGrid"></section>
</main>

<div class="drop-overlay" id="dropOverlay">
    <div class="drop-overlay-card">
        <div style="font-size:36px">📚</div>
        <h3>松开鼠标立即上传至 FirstLove</h3>
        <p>支持单卷归档、多卷合集文件夹与散装图片目录自动打包</p>
    </div>
</div>

<div class="modal-backdrop" id="detailModal">
    <div class="modal-dialog">
        <div class="modal-header">
            <h3 id="modalTitle">漫画详情</h3>
            <button class="icon-button" id="modalCloseBtn">✕ 关闭</button>
        </div>
        <div class="modal-body" id="modalBody"></div>
        <div class="modal-footer" id="modalFooter"></div>
    </div>
</div>

<div class="toast-stack" id="toastStack"></div>

<script>
(() => {
    const CHUNK_SIZE = 16 * 1024 * 1024; // 16MB 流式分片，稳传数 GB 归档
    let allRecords = [];
    let isUploading = false;
    let activeAppendRecordId = null;
    let currentModalRecordId = null;

    // 主题初始化与切换
    const savedTheme = localStorage.getItem('fl_wifi_theme');
    const prefersDark = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
    document.documentElement.setAttribute('data-theme', savedTheme || (prefersDark ? 'dark' : 'light'));

    document.getElementById('themeToggleBtn').addEventListener('click', () => {
        const cur = document.documentElement.getAttribute('data-theme');
        const next = cur === 'dark' ? 'light' : 'dark';
        document.documentElement.setAttribute('data-theme', next);
        localStorage.setItem('fl_wifi_theme', next);
    });

    const mergeCheck = document.getElementById('mergeCollectionCheck');
    const customTitleInput = document.getElementById('customCollectionTitle');
    mergeCheck.addEventListener('change', () => {
        customTitleInput.style.display = mergeCheck.checked ? 'inline-block' : 'none';
    });

    function showToast(msg, type = 'success') {
        const stack = document.getElementById('toastStack');
        const el = document.createElement('div');
        el.className = `toast ${type}`;
        el.textContent = msg;
        stack.appendChild(el);
        setTimeout(() => { el.remove(); }, 3800);
    }

    function formatBytes(bytes) {
        if (!bytes || bytes <= 0) return '0 B';
        const units = ['B', 'KB', 'MB', 'GB'];
        let i = 0, val = bytes;
        while (val >= 1024 && i < units.length - 1) { val /= 1024; i++; }
        return `${val.toFixed(i === 0 ? 0 : (val >= 100 ? 0 : 1))} ${units[i]}`;
    }

    async function loadLibrary() {
        try {
            const res = await fetch('/api/library', { cache: 'no-store' });
            if (!res.ok) throw new Error('HTTP ' + res.status);
            const data = await res.json();
            allRecords = data.records || [];
            document.getElementById('libraryStatsPill').textContent =
                `${data.totalCount || 0} 部 · ${formatBytes(data.totalSizeBytes || 0)}`;
            renderGrid();
            if (currentModalRecordId) {
                const updated = allRecords.find(r => r.id === currentModalRecordId);
                if (updated) openDetailModal(updated);
                else closeDetailModal();
            }
        } catch (err) {
            showToast('无法连接设备书库：' + err.message, 'error');
        }
    }

    function renderGrid() {
        const grid = document.getElementById('mangaGrid');
        const kw = document.getElementById('searchInput').value.trim().toLowerCase();
        const sortBy = document.getElementById('sortSelect').value;

        let list = allRecords.filter(r => {
            if (!kw) return true;
            return (r.title || '').toLowerCase().includes(kw) ||
                   (r.author || '').toLowerCase().includes(kw);
        });

        list.sort((a, b) => {
            if (sortBy === 'title') return (a.title || '').localeCompare(b.title || '', 'zh-CN', { numeric: true });
            if (sortBy === 'size') return (b.fileSizeBytes || 0) - (a.fileSizeBytes || 0);
            return (b.importedAt || 0) - (a.importedAt || 0);
        });

        if (list.length === 0) {
            grid.innerHTML = `
                <div class="empty-state">
                    <h3>${allRecords.length === 0 ? '书库暂无本地漫画' : '没有匹配的搜索结果'}</h3>
                    <p>${allRecords.length === 0 ? '将电脑上的 CBZ / ZIP / PDF / EPUB 或漫画图片文件夹拖入上方区域即可秒上书架' : '请尝试其他搜索关键词'}</p>
                </div>`;
            return;
        }

        grid.innerHTML = '';
        for (const rec of list) {
            const card = document.createElement('article');
            card.className = 'manga-card';
            const coverId = encodeURIComponent(rec.coverVolumeId || rec.id);
            const volBadge = rec.volumeCount > 1 ? `<span class="badge-volumes">共 ${rec.volumeCount} 册</span>` : '';

            card.innerHTML = `
                <div class="cover-wrap" data-action="detail">
                    <img src="/api/cover?id=${coverId}&t=${rec.importedAt || 0}" alt="" loading="lazy">
                    <span class="badge-format">${escapeHtml(rec.format)}</span>
                    ${volBadge}
                </div>
                <div class="card-body">
                    <div class="card-title" title="${escapeHtml(rec.title)}">${escapeHtml(rec.title)}</div>
                    <div class="card-info">${rec.chapterCount} 话 · ${rec.pageCount} 页 · ${formatBytes(rec.fileSizeBytes)}</div>
                    <div class="card-actions">
                        <button class="mini-btn" data-action="detail">分册</button>
                        <button class="mini-btn" data-action="append">+追加</button>
                        <button class="mini-btn" data-action="download">导出</button>
                        <button class="mini-btn danger" data-action="delete">删除</button>
                    </div>
                </div>
            `;

            card.addEventListener('click', (e) => {
                const target = e.target.closest('[data-action]');
                if (!target) return;
                const act = target.dataset.action;
                if (act === 'detail') openDetailModal(rec);
                else if (act === 'append') triggerAppendFiles(rec.id, false);
                else if (act === 'download') window.location.href = `/api/download?recordId=${encodeURIComponent(rec.id)}`;
                else if (act === 'delete') confirmDeleteRecord(rec);
            });
            grid.appendChild(card);
        }
    }

    function escapeHtml(str) {
        return String(str || '').replace(/[&<>"']/g, c => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
        }[c]));
    }

    // 详情与分册管理弹窗
    function openDetailModal(rec) {
        currentModalRecordId = rec.id;
        const modal = document.getElementById('detailModal');
        document.getElementById('modalTitle').textContent = `${rec.title}（共 ${rec.volumeCount} 册）`;

        const body = document.getElementById('modalBody');
        const vols = rec.volumes || [];
        body.innerHTML = `
            <div style="display:flex;gap:8px;margin-bottom:14px;flex-wrap:wrap;">
                <button class="btn btn-primary" id="modalAppendFilesBtn">+ 追加新分册文件</button>
                <button class="btn btn-secondary" id="modalAppendFolderBtn">+ 追加散图文件夹</button>
                <button class="btn btn-ghost" id="modalRenameBtn">✎ 修改书名</button>
            </div>
            <div class="vol-list" id="modalVolList"></div>
        `;

        const volList = body.querySelector('#modalVolList');
        vols.forEach((vol) => {
            const row = document.createElement('div');
            row.className = 'vol-row';
            const isCover = (rec.coverVolumeId || rec.id) === vol.id;
            row.innerHTML = `
                <img class="vol-thumb" src="/api/cover?id=${encodeURIComponent(vol.id)}" alt="">
                <div class="vol-info">
                    <div class="vol-title">${escapeHtml(vol.shortLabel)} · ${escapeHtml(vol.title)}</div>
                    <div class="vol-sub">${escapeHtml(vol.format)} · ${vol.pageCount} 页 · ${formatBytes(vol.fileSizeBytes)}${isCover ? ' · ★当前合集封面' : ''}</div>
                </div>
                <div class="vol-btns">
                    ${vols.length > 1 && !isCover ? `<button class="mini-btn" style="padding:6px 10px" data-vact="cover">设封面</button>` : ''}
                    <button class="mini-btn" style="padding:6px 10px" data-vact="dl">下载</button>
                    <button class="mini-btn danger" style="padding:6px 10px" data-vact="del">删除</button>
                </div>
            `;
            row.addEventListener('click', async (e) => {
                const btn = e.target.closest('[data-vact]');
                if (!btn) return;
                const vact = btn.dataset.vact;
                if (vact === 'dl') {
                    window.location.href = `/api/download?recordId=${encodeURIComponent(rec.id)}&volumeId=${encodeURIComponent(vol.id)}`;
                } else if (vact === 'cover') {
                    await postJSON('/api/setCover', { recordId: rec.id, volumeId: vol.id });
                    showToast('已更新合集封面');
                    await loadLibrary();
                } else if (vact === 'del') {
                    const tip = vols.length <= 1
                        ? `确定彻底删除《${rec.title}》吗？`
                        : `确定从合集中删除「${vol.shortLabel}」吗？`;
                    if (!confirm(tip)) return;
                    await postJSON('/api/delete', { recordId: rec.id, volumeId: vol.id });
                    showToast('已删除分册');
                    await loadLibrary();
                }
            });
            volList.appendChild(row);
        });

        body.querySelector('#modalAppendFilesBtn').onclick = () => triggerAppendFiles(rec.id, false);
        body.querySelector('#modalAppendFolderBtn').onclick = () => triggerAppendFiles(rec.id, true);
        body.querySelector('#modalRenameBtn').onclick = async () => {
            const next = prompt('请输入新的漫画标题：', rec.title);
            if (!next || !next.trim() || next.trim() === rec.title) return;
            await postJSON('/api/rename', { recordId: rec.id, newTitle: next.trim() });
            showToast('标题已更新并同步书架');
            await loadLibrary();
        };

        const footer = document.getElementById('modalFooter');
        footer.innerHTML = `
            <button class="btn btn-ghost" id="modalDownloadAllBtn">导出整部漫画</button>
            <button class="btn btn-danger" id="modalDeleteAllBtn">整部彻底删除</button>
        `;
        footer.querySelector('#modalDownloadAllBtn').onclick = () => {
            window.location.href = `/api/download?recordId=${encodeURIComponent(rec.id)}`;
        };
        footer.querySelector('#modalDeleteAllBtn').onclick = () => confirmDeleteRecord(rec);

        modal.classList.add('open');
    }

    function closeDetailModal() {
        currentModalRecordId = null;
        document.getElementById('detailModal').classList.remove('open');
    }
    document.getElementById('modalCloseBtn').onclick = closeDetailModal;
    document.getElementById('detailModal').addEventListener('click', (e) => {
        if (e.target.id === 'detailModal') closeDetailModal();
    });

    async function confirmDeleteRecord(rec) {
        if (!confirm(`确定从设备永久删除《${rec.title}》并移出书架吗？`)) return;
        try {
            await postJSON('/api/delete', { recordId: rec.id, volumeId: null });
            showToast(`已删除《${rec.title}》`);
            if (currentModalRecordId === rec.id) closeDetailModal();
            await loadLibrary();
        } catch (err) {
            showToast('删除失败：' + err.message, 'error');
        }
    }

    async function postJSON(url, payload) {
        const res = await fetch(url, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(payload)
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok || data.ok === false) {
            throw new Error(data.message || ('HTTP ' + res.status));
        }
        return data;
    }

    function triggerAppendFiles(recordId, isFolder) {
        if (isUploading) {
            showToast('当前有传输任务正在进行，请稍候', 'error');
            return;
        }
        activeAppendRecordId = recordId;
        const input = document.getElementById(isFolder ? 'appendFolderInput' : 'appendFilesInput');
        input.value = '';
        input.click();
    }

    // 绑定上传选择器
    document.getElementById('pickFilesBtn').onclick = () => {
        if (isUploading) return showToast('当前正在上传中，请等待完成', 'error');
        const input = document.getElementById('fileInput');
        input.value = '';
        input.click();
    };
    document.getElementById('pickFolderBtn').onclick = () => {
        if (isUploading) return showToast('当前正在上传中，请等待完成', 'error');
        const input = document.getElementById('folderInput');
        input.value = '';
        input.click();
    };

    document.getElementById('fileInput').onchange = (e) => {
        if (e.target.files.length > 0) {
            const list = Array.from(e.target.files).map(f => ({ file: f, relativePath: f.name }));
            runUploadBatch(list, { targetRecordId: null });
        }
    };
    document.getElementById('folderInput').onchange = (e) => {
        if (e.target.files.length > 0) {
            const list = Array.from(e.target.files).map(f => ({
                file: f,
                relativePath: f.webkitRelativePath || f.name
            }));
            runUploadBatch(list, { targetRecordId: null });
        }
    };
    document.getElementById('appendFilesInput').onchange = (e) => {
        const rid = activeAppendRecordId;
        activeAppendRecordId = null;
        if (rid && e.target.files.length > 0) {
            const list = Array.from(e.target.files).map(f => ({ file: f, relativePath: f.name }));
            runUploadBatch(list, { targetRecordId: rid });
        }
    };
    document.getElementById('appendFolderInput').onchange = (e) => {
        const rid = activeAppendRecordId;
        activeAppendRecordId = null;
        if (rid && e.target.files.length > 0) {
            const list = Array.from(e.target.files).map(f => ({
                file: f,
                relativePath: f.webkitRelativePath || f.name
            }));
            runUploadBatch(list, { targetRecordId: rid });
        }
    };

    // 全局拖拽上传（支持递归读取文件夹树 webkitGetAsEntry）
    let dragDepth = 0;
    const dropOverlay = document.getElementById('dropOverlay');
    window.addEventListener('dragenter', (e) => {
        e.preventDefault();
        dragDepth++;
        dropOverlay.classList.add('active');
    });
    window.addEventListener('dragover', (e) => { e.preventDefault(); });
    window.addEventListener('dragleave', (e) => {
        e.preventDefault();
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) dropOverlay.classList.remove('active');
    });
    window.addEventListener('drop', async (e) => {
        e.preventDefault();
        dragDepth = 0;
        dropOverlay.classList.remove('active');
        if (isUploading) return showToast('当前正在上传中，请稍候再拖入', 'error');

        const items = e.dataTransfer ? e.dataTransfer.items : null;
        let collected = [];
        if (items && items.length > 0 && typeof items[0].webkitGetAsEntry === 'function') {
            const entries = [];
            for (let i = 0; i < items.length; i++) {
                const entry = items[i].webkitGetAsEntry();
                if (entry) entries.push(entry);
            }
            for (const entry of entries) {
                await traverseFileTree(entry, '', collected);
            }
        } else if (e.dataTransfer && e.dataTransfer.files.length > 0) {
            collected = Array.from(e.dataTransfer.files).map(f => ({ file: f, relativePath: f.name }));
        }

        if (collected.length > 0) {
            runUploadBatch(collected, { targetRecordId: null });
        }
    });

    function traverseFileTree(entry, parentPath, out) {
        return new Promise((resolve) => {
            if (entry.isFile) {
                entry.file((file) => {
                    if (!file.name.startsWith('.')) {
                        const rel = parentPath ? `${parentPath}/${file.name}` : file.name;
                        out.push({ file, relativePath: rel });
                    }
                    resolve();
                }, () => resolve());
            } else if (entry.isDirectory) {
                if (entry.name.startsWith('.') || entry.name === '__MACOSX') return resolve();
                const nextParent = parentPath ? `${parentPath}/${entry.name}` : entry.name;
                const reader = entry.createReader();
                const readBatch = () => {
                    reader.readEntries(async (entries) => {
                        if (!entries || entries.length === 0) return resolve();
                        for (const child of entries) {
                            await traverseFileTree(child, nextParent, out);
                        }
                        readBatch();
                    }, () => resolve());
                };
                readBatch();
            } else {
                resolve();
            }
        });
    }

    // 核心分片上传与入库流程
    async function runUploadBatch(rawItems, { targetRecordId }) {
        const items = rawItems.filter(it => {
            const name = (it.file.name || '').toLowerCase();
            return name && !name.startsWith('.') && name !== 'thumbs.db' && name !== 'desktop.ini';
        });
        if (items.length === 0) {
            showToast('未检测到有效漫画或图片文件', 'error');
            return;
        }

        isUploading = true;
        const panel = document.getElementById('transferPanel');
        const titleEl = document.getElementById('transferTitle');
        const speedEl = document.getElementById('transferSpeed');
        const barEl = document.getElementById('transferBar');
        const curFileEl = document.getElementById('transferCurrentFile');
        const counterEl = document.getElementById('transferCounter');
        panel.classList.add('visible');

        const batchId = 'b_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
        const totalBytes = items.reduce((acc, it) => acc + (it.file.size || 0), 0);
        let uploadedBytesBeforeCurrentChunk = 0;
        const startTime = performance.now();

        try {
            for (let fIdx = 0; fIdx < items.length; fIdx++) {
                const { file, relativePath } = items[fIdx];
                const fileId = 'f_' + fIdx;
                const totalChunks = Math.max(1, Math.ceil(file.size / CHUNK_SIZE));
                counterEl.textContent = `${fIdx + 1} / ${items.length}`;
                titleEl.textContent = targetRecordId ? '正在上传追加分册...' : '正在高速传输至设备...';

                for (let cIdx = 0; cIdx < totalChunks; cIdx++) {
                    const start = cIdx * CHUNK_SIZE;
                    const end = Math.min(start + CHUNK_SIZE, file.size);
                    const blob = file.slice(start, end);

                    curFileEl.textContent = totalChunks > 1
                        ? `${relativePath}（分片 ${cIdx + 1}/${totalChunks}）`
                        : relativePath;

                    await sendChunk({
                        batchId,
                        fileId,
                        relativePath,
                        chunkIndex: cIdx,
                        totalChunks,
                        totalSize: file.size,
                        blob,
                        onProgress: (loadedInChunk) => {
                            const currentTotal = uploadedBytesBeforeCurrentChunk + loadedInChunk;
                            const pct = totalBytes > 0 ? Math.min(100, (currentTotal / totalBytes) * 100) : 100;
                            barEl.style.width = pct.toFixed(1) + '%';
                            const elapsedSec = Math.max(0.1, (performance.now() - startTime) / 1000);
                            const speedMB = (currentTotal / (1024 * 1024)) / elapsedSec;
                            speedEl.textContent = `${speedMB.toFixed(1)} MB/s · ${pct.toFixed(0)}%`;
                        }
                    });

                    uploadedBytesBeforeCurrentChunk += blob.size;
                }
            }

            barEl.style.width = '100%';
            titleEl.textContent = '正在设备端解析封面、封装归档并同步书架...';
            curFileEl.textContent = '请稍候，大体积漫画或散图自动打包可能需要数秒';

            const mergeAsCollection = !targetRecordId && document.getElementById('mergeCollectionCheck').checked;
            const collectionTitle = mergeAsCollection ? document.getElementById('customCollectionTitle').value.trim() : '';

            const result = await postJSON('/api/finalizeBatch', {
                batchId,
                targetRecordId,
                mergeAsCollection,
                collectionTitle
            });

            showToast(result.message || '上传并导入成功！', 'success');
            await loadLibrary();
        } catch (err) {
            showToast('上传失败：' + err.message, 'error');
        } finally {
            isUploading = false;
            setTimeout(() => {
                if (!isUploading) panel.classList.remove('visible');
            }, 2200);
        }
    }

    function sendChunk({ batchId, fileId, relativePath, chunkIndex, totalChunks, totalSize, blob, onProgress }) {
        return new Promise((resolve, reject) => {
            const qs = new URLSearchParams({
                batchId,
                fileId,
                relativePath,
                chunkIndex: String(chunkIndex),
                totalChunks: String(totalChunks),
                totalSize: String(totalSize)
            });
            const xhr = new XMLHttpRequest();
            xhr.open('POST', `/api/uploadChunk?${qs.toString()}`);
            xhr.upload.onprogress = (e) => {
                if (e.lengthComputable && onProgress) onProgress(e.loaded);
            };
            xhr.onerror = () => reject(new Error('局域网连接中断，请保持手机屏幕常亮'));
            xhr.onload = () => {
                if (xhr.status >= 200 && xhr.status < 300) resolve();
                else reject(new Error(`设备返回 HTTP ${xhr.status}`));
            };
            xhr.send(blob);
        });
    }

    document.getElementById('refreshBtn').onclick = loadLibrary;
    document.getElementById('searchInput').oninput = renderGrid;
    document.getElementById('sortSelect').onchange = renderGrid;

    loadLibrary();
})();
</script>
</body>
</html>
"""#
}
