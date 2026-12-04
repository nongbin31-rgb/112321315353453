#!/usr/bin/env python3
"""
KedaOnlineReader PC GPU Inference Sidecar Server (RTX 3060 / chaiNNer Ready)
- Zero extra pip install required: runs directly inside chaiNNer's bundled Python
  or any PyTorch + spandrel environment using Python stdlib HTTP server.
- Supports Mode A (WebDAV disk zero-upload direct read) & Mode B (raw image bytes).
- Optimized for NVIDIA RTX 3060 12GB: FP16 Tensor Core, TF32, 3-model VRAM LRU pool,
  feathered seamless tiling, priority queue preemption, client-disconnect skip,
  BW/Color auto-routing, optional ink enhancement, and safe iOS resolution clamping.
"""

from __future__ import annotations

import argparse
import hashlib
import heapq
import html
import io
import json
import os
import queue
import select
import socket
import sys
import threading
import time
import traceback
import urllib.parse
import warnings
import zipfile
from collections import OrderedDict
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

# Suppress Windows modal DLL error popups (e.g. mismatched torchvision/image.pyd)
# BEFORE importing torch / torchvision / spandrel.
if sys.platform == "win32":
    try:
        import ctypes
        ctypes.windll.kernel32.SetErrorMode(0x0001 | 0x0002 | 0x8000)
    except Exception:
        pass

warnings.filterwarnings("ignore", message=".*Failed to load image Python extension.*")
warnings.filterwarnings("ignore", message=".*torch.meshgrid: in an upcoming release.*")

import numpy as np
import torch

try:
    from PIL import Image, ImageOps
    HAS_PIL = True
except Exception:
    HAS_PIL = False

try:
    import cv2
    HAS_CV2 = True
except Exception:
    HAS_CV2 = False

try:
    from spandrel import ImageModelDescriptor, ModelLoader
    HAS_SPANDREL = True
except Exception:
    HAS_SPANDREL = False


SERVER_VERSION = "1.0.0"
MODEL_EXTENSIONS = {".pth", ".pt", ".safetensors", ".ckpt"}
IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".gif"}
DEFAULT_CONFIG_PATH = Path(__file__).with_name("config.json")


def default_config() -> Dict[str, Any]:
    dirs = [str(Path.home() / "chaiNNer" / "models")]
    # Auto-detect chaiNNer's recent PyTorch model directory if present on Windows
    appdata = os.environ.get("APPDATA")
    if appdata:
        settings_path = Path(appdata) / "chaiNNer" / "settings.json"
        if settings_path.exists():
            try:
                settings = json.loads(settings_path.read_text(encoding="utf-8"))
                last_dirs = settings.get("storage", {}).get("lastDirectories", {})
                pt_dir = last_dirs.get("chainner:pytorch:load_model-0")
                if isinstance(pt_dir, str) and pt_dir.strip() and Path(pt_dir.strip()).exists():
                    if pt_dir.strip() not in dirs:
                        dirs.insert(0, pt_dir.strip())
            except Exception:
                pass
    return {
        "host": "0.0.0.0",
        "port": 9090,
        "token": "",
        "modelDirs": [d for d in dirs if d and Path(d).exists()] or dirs,
        "comicRoot": "",
        "maxLoadedModels": 2,
        "preferFP16": True,
        "cnnTileSize": 384,
        "transformerTileSize": 384,
        "tileOverlap": 24,
        "defaultMaxLongEdge": 4096,
        "defaultMaxPixels": 32000000,
    }


def load_config(path: Path) -> Dict[str, Any]:
    cfg = default_config()
    if path.exists():
        try:
            loaded = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                cfg.update(loaded)
        except Exception as exc:
            print(f"[Warn] Failed to load config {path}: {exc}", file=sys.stderr)
    return cfg


def save_config(path: Path, cfg: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(cfg, indent=2, ensure_ascii=False), encoding="utf-8")


def get_lan_ips() -> List[str]:
    ips: List[str] = []
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        sock.close()
        if ip and not ip.startswith("127."):
            ips.append(ip)
    except Exception:
        pass
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips


def decode_image_bytes_to_rgb(raw_bytes: bytes) -> np.ndarray:
    """Decodes raw image bytes to HxWx3 uint8 RGB numpy array."""
    if HAS_PIL:
        with Image.open(io.BytesIO(raw_bytes)) as img:
            img = ImageOps.exif_transpose(img)
            if img.mode in ("RGBA", "LA") or (img.mode == "P" and "transparency" in img.info):
                rgba = img.convert("RGBA")
                bg = Image.new("RGBA", rgba.size, (255, 255, 255, 255))
                bg.alpha_composite(rgba)
                rgb = bg.convert("RGB")
            else:
                rgb = img.convert("RGB")
            return np.asarray(rgb, dtype=np.uint8)
    if HAS_CV2:
        arr = np.frombuffer(raw_bytes, dtype=np.uint8)
        bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        if bgr is None:
            raise ValueError("cv2.imdecode failed")
        return cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
    raise RuntimeError("Neither Pillow nor OpenCV is installed in this Python environment.")


def encode_rgb_to_bytes(
    rgb: np.ndarray,
    fmt: str = "webp",
    quality: int = 90,
) -> Tuple[bytes, str]:
    """Encodes HxWx3 uint8 RGB array to compressed WebP/JPEG/PNG bytes."""
    fmt_clean = (fmt or "webp").strip().lower()
    quality_clamped = max(40, min(100, int(quality)))

    if HAS_PIL:
        pil_img = Image.fromarray(rgb, mode="RGB")
        buf = io.BytesIO()
        if fmt_clean == "png":
            pil_img.save(buf, format="PNG", compress_level=3)
            return buf.getvalue(), "image/png"
        if fmt_clean in ("jpg", "jpeg"):
            pil_img.save(buf, format="JPEG", quality=quality_clamped, optimize=True)
            return buf.getvalue(), "image/jpeg"
        try:
            pil_img.save(buf, format="WEBP", quality=quality_clamped, method=3)
            return buf.getvalue(), "image/webp"
        except Exception:
            buf = io.BytesIO()
            pil_img.save(buf, format="JPEG", quality=quality_clamped, optimize=True)
            return buf.getvalue(), "image/jpeg"

    if HAS_CV2:
        bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
        if fmt_clean == "png":
            ok, enc = cv2.imencode(".png", bgr, [int(cv2.IMWRITE_PNG_COMPRESSION), 3])
            if ok:
                return enc.tobytes(), "image/png"
        elif fmt_clean in ("jpg", "jpeg"):
            ok, enc = cv2.imencode(".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), quality_clamped])
            if ok:
                return enc.tobytes(), "image/jpeg"
        else:
            ok, enc = cv2.imencode(".webp", bgr, [int(cv2.IMWRITE_WEBP_QUALITY), quality_clamped])
            if ok:
                return enc.tobytes(), "image/webp"
    raise RuntimeError("Failed to encode output image (no Pillow/OpenCV support).")


def resize_rgb_exact(
    rgb: np.ndarray,
    target_w: int,
    target_h: int,
) -> np.ndarray:
    """Resizes RGB array to exact (target_w, target_h) with high-quality Lanczos/Area filtering."""
    h, w = rgb.shape[:2]
    tw = max(1, int(target_w))
    th = max(1, int(target_h))
    if w == tw and h == th:
        return rgb
    if HAS_PIL:
        resized = Image.fromarray(rgb, mode="RGB").resize((tw, th), Image.Resampling.LANCZOS)
        return np.asarray(resized, dtype=np.uint8)
    if HAS_CV2:
        interp = cv2.INTER_AREA if (tw < w or th < h) else cv2.INTER_LANCZOS4
        return cv2.resize(rgb, (tw, th), interpolation=interp)
    return rgb


def resize_rgb_if_needed(
    rgb: np.ndarray,
    max_long_edge: int,
    max_pixels: int,
) -> Tuple[np.ndarray, bool]:
    """Safely clamps huge upscaled images so iPhone never hits Jetsam OOM."""
    h, w = rgb.shape[:2]
    scale = 1.0
    if max_long_edge > 0 and max(h, w) > max_long_edge:
        scale = min(scale, float(max_long_edge) / float(max(h, w)))
    if max_pixels > 0 and (h * w) > max_pixels:
        scale = min(scale, (float(max_pixels) / float(h * w)) ** 0.5)

    if scale >= 0.999:
        return rgb, False

    new_w = max(1, int(round(w * scale)))
    new_h = max(1, int(round(h * scale)))
    if HAS_PIL:
        resized = Image.fromarray(rgb, mode="RGB").resize((new_w, new_h), Image.Resampling.LANCZOS)
        return np.asarray(resized, dtype=np.uint8), True
    if HAS_CV2:
        resized = cv2.resize(rgb, (new_w, new_h), interpolation=cv2.INTER_AREA)
        return resized, True
    return rgb, False


def is_grayscale_manga_page(rgb: np.ndarray) -> bool:
    """Fast 1ms check to tell monochrome manga apart from full-color webtoon/illustrations."""
    h, w = rgb.shape[:2]
    step_y = max(1, h // 96)
    step_x = max(1, w // 96)
    sample = rgb[::step_y, ::step_x].astype(np.int16)
    max_ch = np.max(sample, axis=2)
    min_ch = np.min(sample, axis=2)
    chroma = max_ch - min_ch
    mean_chroma = float(np.mean(chroma))
    colorful_ratio = float(np.mean(chroma > 22))
    return mean_chroma < 7.5 and colorful_ratio < 0.03


def apply_ink_enhance(rgb: np.ndarray) -> np.ndarray:
    """Gentle black/white point stretch to crisp ink lines & clean yellowed scan background."""
    arr = rgb.astype(np.float32)
    # 12 -> 0, 246 -> 255
    arr = (arr - 10.0) * (255.0 / 236.0)
    np.clip(arr, 0.0, 255.0, out=arr)
    return arr.astype(np.uint8)


class ModelDescriptorEntry:
    def __init__(
        self,
        model_id: str,
        name: str,
        rel_path: str,
        full_path: Path,
        size_mb: float,
        inferred_scale: int,
        inferred_arch: str,
        is_bw_hint: bool,
    ):
        self.id = model_id
        self.name = name
        self.rel_path = rel_path
        self.full_path = full_path
        self.size_mb = size_mb
        self.scale = inferred_scale
        self.architecture = inferred_arch
        self.is_bw_hint = is_bw_hint
        self.runtime_verified = False


class ModelRegistry:
    """Recursively scans configured model folders (e.g., chaiNNer models directory)."""

    def __init__(self, model_dirs: List[str]):
        self._lock = threading.Lock()
        self._model_dirs = [d for d in model_dirs if d and str(d).strip()]
        self._entries: Dict[str, ModelDescriptorEntry] = {}
        self._ordered_ids: List[str] = []
        self.scan()

    def update_dirs(self, model_dirs: List[str]) -> int:
        with self._lock:
            self._model_dirs = [d for d in model_dirs if d and str(d).strip()]
        return self.scan()

    def scan(self) -> int:
        entries: Dict[str, ModelDescriptorEntry] = {}
        ordered: List[str] = []
        seen_real: set[str] = set()

        for dir_str in self._model_dirs:
            root = Path(os.path.expanduser(dir_str)).resolve()
            if not root.exists() or not root.is_dir():
                continue
            for file_path in sorted(root.rglob("*")):
                if not file_path.is_file():
                    continue
                if file_path.suffix.lower() not in MODEL_EXTENSIONS:
                    continue
                # Skip tiny Python .pth path files (e.g. distutils-precedence.pth) or corrupt placeholders
                try:
                    file_size = file_path.stat().st_size
                except OSError:
                    continue
                if file_size < 50 * 1024:
                    continue
                try:
                    real_key = str(file_path.resolve()).lower()
                except Exception:
                    real_key = str(file_path).lower()
                if real_key in seen_real:
                    continue
                seen_real.add(real_key)

                rel = file_path.relative_to(root).as_posix()
                digest = hashlib.sha1(rel.encode("utf-8")).hexdigest()[:10]
                stem = file_path.stem
                lower = rel.lower()

                scale = self._infer_scale(lower)
                arch = self._infer_arch(lower)
                is_bw = any(k in lower for k in ("manga", "mangajanai", "_bw", "bw_", "grayscale", "halftone", "screentone"))
                size_mb = round(file_path.stat().st_size / (1024.0 * 1024.0), 2)
                model_id = f"{stem}_{digest}"

                entry = ModelDescriptorEntry(
                    model_id=model_id,
                    name=stem,
                    rel_path=rel,
                    full_path=file_path,
                    size_mb=size_mb,
                    inferred_scale=scale,
                    inferred_arch=arch,
                    is_bw_hint=is_bw,
                )
                entries[model_id] = entry
                ordered.append(model_id)

        with self._lock:
            self._entries = entries
            self._ordered_ids = ordered
        return len(ordered)

    def get(self, model_id_or_name: Optional[str]) -> Optional[ModelDescriptorEntry]:
        with self._lock:
            if not self._ordered_ids:
                return None
            if not model_id_or_name:
                return self._entries[self._ordered_ids[0]]
            if model_id_or_name in self._entries:
                return self._entries[model_id_or_name]
            target_lower = model_id_or_name.strip().lower()
            for mid in self._ordered_ids:
                ent = self._entries[mid]
                if ent.name.lower() == target_lower or ent.rel_path.lower() == target_lower:
                    return ent
            for mid in self._ordered_ids:
                ent = self._entries[mid]
                if target_lower in ent.name.lower():
                    return ent
            return None

    def list_payload(self, loaded_ids: set[str]) -> List[Dict[str, Any]]:
        with self._lock:
            result = []
            for mid in self._ordered_ids:
                e = self._entries[mid]
                result.append({
                    "id": e.id,
                    "name": e.name,
                    "relPath": e.rel_path,
                    "sizeMB": e.size_mb,
                    "scale": e.scale,
                    "architecture": e.architecture,
                    "isBWRecommended": e.is_bw_hint,
                    "loadedInVRAM": e.id in loaded_ids,
                })
            return result

    @staticmethod
    def _infer_scale(lower_name: str) -> int:
        if any(tag in lower_name for tag in ("4x", "x4", "_4x_", "up4x")):
            return 4
        if any(tag in lower_name for tag in ("3x", "x3", "up3x")):
            return 3
        if any(tag in lower_name for tag in ("1x", "x1", "up1x", "denoise_1x", "dejpeg")):
            return 1
        return 2

    @staticmethod
    def _infer_arch(lower_name: str) -> str:
        if "dat" in lower_name:
            return "DAT"
        if "hat" in lower_name:
            return "HAT"
        if "swin" in lower_name:
            return "SwinIR"
        if "omni" in lower_name:
            return "OmniSR"
        if "plksr" in lower_name:
            return "RealPLKSR"
        if "cugan" in lower_name:
            return "Real-CUGAN"
        if "span" in lower_name:
            return "SPAN"
        if "esrgan" in lower_name or "mangajanai" in lower_name or "illustrationjanai" in lower_name:
            return "ESRGAN"
        return "PyTorch"


class LoadedModelBundle:
    def __init__(
        self,
        entry: ModelDescriptorEntry,
        model: torch.nn.Module,
        scale: int,
        arch_name: str,
        in_ch: int,
        is_fp16: bool,
        use_autocast: bool,
        window_size: int,
    ):
        self.entry = entry
        self.model = model
        self.scale = scale
        self.arch_name = arch_name
        self.in_ch = in_ch
        self.is_fp16 = is_fp16
        self.use_autocast = use_autocast
        self.window_size = window_size


class VRAMModelPool:
    """LRU cache holding up to N hot super-resolution models directly in RTX 3060 VRAM."""

    def __init__(self, max_models: int = 2, prefer_fp16: bool = True):
        self._lock = threading.Lock()
        self.max_models = max(1, int(max_models))
        self.prefer_fp16 = bool(prefer_fp16)
        self.device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
        if self.device.type == "cuda":
            torch.backends.cuda.matmul.allow_tf32 = True
            # Disable exhaustive cuDNN benchmarking so variable comic aspect tiles never stall 5-15s re-tuning
            torch.backends.cudnn.benchmark = False
        self._cache: "OrderedDict[str, LoadedModelBundle]" = OrderedDict()
        self._fp32_forced_ids: set[str] = set()

    def loaded_ids(self) -> set[str]:
        with self._lock:
            return set(self._cache.keys())

    def loaded_names(self) -> List[str]:
        with self._lock:
            return [bundle.entry.name for bundle in self._cache.values()]

    def clear(self) -> None:
        with self._lock:
            self._cache.clear()
        if self.device.type == "cuda":
            torch.cuda.empty_cache()

    def force_fp32(self, model_id: str) -> LoadedModelBundle:
        with self._lock:
            self._fp32_forced_ids.add(model_id)
            bundle = self._cache.pop(model_id, None)
        entry = bundle.entry if bundle else None
        if self.device.type == "cuda":
            torch.cuda.empty_cache()
        if entry is None:
            raise RuntimeError(f"Model {model_id} missing when switching to FP32.")
        return self.get_or_load(entry)

    def get_or_load(self, entry: ModelDescriptorEntry) -> LoadedModelBundle:
        if not HAS_SPANDREL:
            raise RuntimeError("spandrel library is not available in this Python environment.")

        with self._lock:
            if entry.id in self._cache:
                self._cache.move_to_end(entry.id)
                return self._cache[entry.id]

        t0 = time.time()
        loader = ModelLoader(device=torch.device("cpu"))
        desc = loader.load_from_file(str(entry.full_path))
        if not isinstance(desc, ImageModelDescriptor):
            raise TypeError(f"{entry.name} is not a supported image super-resolution model.")

        arch_name = desc.architecture.name if hasattr(desc, "architecture") else entry.architecture
        scale = int(desc.scale)
        in_ch = int(desc.input_channels)
        entry.scale = scale
        entry.architecture = arch_name
        entry.runtime_verified = True

        model = desc.model.eval()
        for p in model.parameters():
            p.requires_grad_(False)

        want_fp16 = (
            self.device.type == "cuda"
            and self.prefer_fp16
            and entry.id not in self._fp32_forced_ids
            and bool(getattr(desc, "supports_half", True))
        )
        is_transformer = any(k in arch_name.lower() for k in ("dat", "hat", "swin"))
        # Transformers (DAT2/HAT/SwinIR) frequently mix float32 buffers inside attention layers;
        # torch.amp.autocast('cuda', float16) retains Tensor Core speed without dtype mismatches.
        use_autocast = bool(want_fp16 and is_transformer)
        use_fp16 = bool(want_fp16 and not use_autocast)

        # If free VRAM is tight on shared desktop GPU, evict idle models before loading a new one
        if self.device.type == "cuda":
            try:
                free_b, _ = torch.cuda.mem_get_info(0)
                if free_b < 2_400 * 1024 * 1024:
                    with self._lock:
                        while len(self._cache) > 0:
                            _, evicted = self._cache.popitem(last=False)
                            del evicted
                    torch.cuda.empty_cache()
            except Exception:
                pass

        model = model.to(self.device)
        if use_fp16:
            try:
                model = model.half()
            except Exception:
                use_fp16 = False
                model = model.float()
        else:
            model = model.float()

        window_size = self._detect_window_mod(arch_name, model)
        bundle = LoadedModelBundle(
            entry=entry,
            model=model,
            scale=scale,
            arch_name=arch_name,
            in_ch=in_ch,
            is_fp16=use_fp16,
            use_autocast=use_autocast,
            window_size=window_size,
        )

        with self._lock:
            while len(self._cache) >= self.max_models:
                _, evicted = self._cache.popitem(last=False)
                del evicted
            self._cache[entry.id] = bundle

        if self.device.type == "cuda":
            torch.cuda.empty_cache()

        elapsed = (time.time() - t0) * 1000.0
        prec = "AMP-FP16" if use_autocast else ("FP16" if use_fp16 else "FP32")
        print(f"[VRAM] Loaded {entry.name} ({arch_name}, {scale}x, {prec}) in {elapsed:.0f}ms")
        return bundle

    @staticmethod
    def _detect_window_mod(arch_name: str, model: torch.nn.Module) -> int:
        if hasattr(model, "window_size"):
            try:
                ws = int(getattr(model, "window_size"))
                if ws > 1:
                    return max(16, ws * 2)
            except Exception:
                pass
        lower = arch_name.lower()
        if any(k in lower for k in ("dat", "hat", "swin")):
            return 32
        if "cugan" in lower or "unet" in lower:
            return 16
        return 8


class UpscaleEngine:
    """Runs feathered tiled or whole-image inference on CUDA/CPU with OOM backoff."""

    def __init__(self, pool: VRAMModelPool, cfg: Dict[str, Any]):
        self.pool = pool
        self.cfg = cfg

    def infer(self, rgb: np.ndarray, entry: ModelDescriptorEntry) -> Tuple[np.ndarray, int]:
        bundle = self.pool.get_or_load(entry)
        try:
            out = self._run_with_bundle(rgb, bundle)
            return out, bundle.scale
        except RuntimeError as exc:
            msg = str(exc).lower()
            if bundle.is_fp16 and ("half" in msg or "nan" in msg or "not implemented" in msg or "dtype" in msg):
                print(f"[Warn] Retrying {entry.name} in FP32 due to FP16 runtime error: {exc}")
                bundle = self.pool.force_fp32(entry.id)
                out = self._run_with_bundle(rgb, bundle)
                return out, bundle.scale
            raise

    def _choose_safe_tile_and_whole(self, bundle: LoadedModelBundle) -> Tuple[int, int]:
        arch_lower = bundle.arch_name.lower()
        is_transformer = any(k in arch_lower for k in ("dat", "hat", "swin"))
        is_lightweight_cnn = any(k in arch_lower for k in ("span", "compact", "cugan"))
        free_mb = 8000
        if self.pool.device.type == "cuda":
            try:
                free_b, _ = torch.cuda.mem_get_info(0)
                free_mb = int(free_b // (1024 * 1024))
            except Exception:
                pass

        if is_transformer:
            base_tile = int(self.cfg.get("transformerTileSize", 384))
            safe_cap = 384 if (free_mb >= 4500 and bundle.scale <= 2) else 256
            return min(base_tile, safe_cap), 0

        if bundle.scale >= 4:
            # 4x RRDB / ESRGAN peaks >2GB at 512px and triggers slow Windows WDDM Shared GPU Memory paging.
            # At 256px (FP16 ~527MB peak) it finishes a 1000x1500 page in ~3.5s cleanly in dedicated VRAM.
            base_tile = int(self.cfg.get("cnnTileSize", 384))
            safe_cap = 320 if (free_mb >= 7500 and (bundle.is_fp16 or bundle.use_autocast)) else 256
            return min(base_tile, safe_cap), 0

        if is_lightweight_cnn:
            safe_cap = 640 if free_mb >= 5000 else 384
            return max(384, min(int(self.cfg.get("cnnTileSize", 384)), safe_cap)), (1_800_000 if free_mb >= 5000 else 0)

        # Standard 2x / 3x deep CNN (e.g. ESRGAN / RealPLKSR)
        base_tile = int(self.cfg.get("cnnTileSize", 384))
        if free_mb < 3500:
            return min(base_tile, 256), 0
        return min(base_tile, 384), (1_000_000 if (bundle.is_fp16 and free_mb >= 6500) else 0)

    def _run_with_bundle(self, rgb: np.ndarray, bundle: LoadedModelBundle) -> np.ndarray:
        h, w = rgb.shape[:2]
        base_tile, max_whole_pixels = self._choose_safe_tile_and_whole(bundle)
        overlap = int(self.cfg.get("tileOverlap", 24))

        # Prepare writable contiguous [1, C, H, W] tensor on target device (silences PyTorch non-writable warning)
        rgb_writable = np.array(rgb, copy=True, order="C")
        if bundle.in_ch == 1:
            gray = np.dot(rgb_writable[..., :3], [0.299, 0.587, 0.114]).astype(np.float32) / 255.0
            tensor = torch.from_numpy(gray).unsqueeze(0).unsqueeze(0)
        else:
            tensor = torch.from_numpy(rgb_writable).permute(2, 0, 1).unsqueeze(0).float().div_(255.0)

        tensor = tensor.to(self.pool.device)
        if bundle.is_fp16:
            tensor = tensor.half()

        with torch.inference_mode():
            # Whole-frame fast path when resolution fits comfortably inside dedicated VRAM
            if max_whole_pixels > 0 and (h * w) <= max_whole_pixels and max(h, w) <= base_tile * 2:
                try:
                    out_t = self._forward_padded(bundle, tensor)
                    return self._tensor_to_rgb(out_t)
                except torch.cuda.OutOfMemoryError:
                    torch.cuda.empty_cache()

            tile = max(128, min(base_tile, max(h, w)))
            while True:
                try:
                    out_t = self._forward_feathered_tiles(bundle, tensor, tile=tile, overlap=overlap)
                    return self._tensor_to_rgb(out_t)
                except torch.cuda.OutOfMemoryError:
                    if self.pool.device.type == "cuda":
                        torch.cuda.empty_cache()
                    if tile <= 128:
                        raise
                    tile = max(128, tile // 2)
                    print(f"[Warn] CUDA OOM, backing off tile size to {tile}")

    def _forward_padded(self, bundle: LoadedModelBundle, tensor: torch.Tensor) -> torch.Tensor:
        _, _, h, w = tensor.shape
        mod = max(4, bundle.window_size)
        pad_h = (mod - h % mod) % mod
        pad_w = (mod - w % mod) % mod
        if pad_h > 0 or pad_w > 0:
            x = torch.nn.functional.pad(tensor, (0, pad_w, 0, pad_h), mode="reflect")
        else:
            x = tensor
        if bundle.use_autocast and self.pool.device.type == "cuda":
            with torch.amp.autocast("cuda", dtype=torch.float16):
                out = bundle.model(x)
        else:
            out = bundle.model(x)
        if torch.isnan(out).any():
            raise RuntimeError("NaN detected in FP16 model output")
        return out[:, :, : h * bundle.scale, : w * bundle.scale].clamp_(0.0, 1.0)

    def _forward_feathered_tiles(
        self,
        bundle: LoadedModelBundle,
        tensor: torch.Tensor,
        tile: int,
        overlap: int,
    ) -> torch.Tensor:
        b, _, h, w = tensor.shape
        scale = bundle.scale
        out_ch = 3 if bundle.in_ch != 1 else 1
        mod = max(4, bundle.window_size)

        # Ensure tile is aligned to window multiple
        tile = max(mod, ((tile + mod - 1) // mod) * mod)
        eff_overlap = min(overlap, tile // 4)
        stride = max(64, tile - eff_overlap * 2)

        xs = self._tile_starts(w, tile, stride)
        ys = self._tile_starts(h, tile, stride)

        acc = torch.zeros((b, out_ch, h * scale, w * scale), dtype=torch.float32, device=tensor.device)
        weight_acc = torch.zeros((b, 1, h * scale, w * scale), dtype=torch.float32, device=tensor.device)

        for y0 in ys:
            y1 = min(y0 + tile, h)
            for x0 in xs:
                x1 = min(x0 + tile, w)
                patch = tensor[:, :, y0:y1, x0:x1]
                out_patch = self._forward_padded(bundle, patch).float()
                _, _, oh, ow = out_patch.shape

                w_mask = self._feather_mask(
                    oh=oh,
                    ow=ow,
                    feather=eff_overlap * scale,
                    has_left=(x0 > 0),
                    has_right=(x1 < w),
                    has_top=(y0 > 0),
                    has_bottom=(y1 < h),
                    device=tensor.device,
                )
                acc[:, :, y0 * scale : y1 * scale, x0 * scale : x1 * scale] += out_patch * w_mask
                weight_acc[:, :, y0 * scale : y1 * scale, x0 * scale : x1 * scale] += w_mask

        merged = acc / weight_acc.clamp_min_(1e-6)
        return merged.clamp_(0.0, 1.0)

    @staticmethod
    def _tile_starts(total: int, tile: int, stride: int) -> List[int]:
        if total <= tile:
            return [0]
        starts: List[int] = []
        pos = 0
        while True:
            if pos + tile >= total:
                starts.append(max(0, total - tile))
                break
            starts.append(pos)
            pos += stride
        return starts

    @staticmethod
    def _feather_mask(
        oh: int,
        ow: int,
        feather: int,
        has_left: bool,
        has_right: bool,
        has_top: bool,
        has_bottom: bool,
        device: torch.device,
    ) -> torch.Tensor:
        wy = torch.ones(oh, dtype=torch.float32, device=device)
        wx = torch.ones(ow, dtype=torch.float32, device=device)
        f = min(feather, oh // 3, ow // 3)
        if f > 1:
            ramp = torch.linspace(0.05, 1.0, steps=f, dtype=torch.float32, device=device)
            if has_top:
                wy[:f] = ramp
            if has_bottom:
                wy[-f:] = torch.flip(ramp, dims=(0,))
            if has_left:
                wx[:f] = ramp
            if has_right:
                wx[-f:] = torch.flip(ramp, dims=(0,))
        return (wy.unsqueeze(1) * wx.unsqueeze(0)).unsqueeze(0).unsqueeze(0)

    @staticmethod
    def _tensor_to_rgb(out_t: torch.Tensor) -> np.ndarray:
        arr = out_t.squeeze(0).float().clamp_(0.0, 1.0)
        if arr.shape[0] == 1:
            arr = arr.repeat(3, 1, 1)
        elif arr.shape[0] > 3:
            arr = arr[:3]
        np_img = (arr.permute(1, 2, 0).cpu().numpy() * 255.0).round().astype(np.uint8)
        return np_img


class ZipReadCache:
    """Thread-safe lightweight cache of ZIP central directory indices for zero-upload WebDAV reads."""

    def __init__(self, max_archives: int = 8):
        self._lock = threading.Lock()
        self._index_cache: "OrderedDict[str, Dict[str, str]]" = OrderedDict()
        self._max_archives = max_archives

    def read_entry(self, archive_path: Path, entry_path: str) -> bytes:
        norm_target = entry_path.replace("\\", "/").lstrip("/")
        cache_key = f"{archive_path}::{archive_path.stat().st_mtime_ns}"

        with self._lock:
            entry_map = self._index_cache.get(cache_key)
            if entry_map is not None:
                self._index_cache.move_to_end(cache_key)

        if entry_map is None:
            with zipfile.ZipFile(archive_path, "r") as zf:
                built: Dict[str, str] = {}
                for name in zf.namelist():
                    if not name.endswith("/"):
                        built[name.replace("\\", "/").lstrip("/").lower()] = name
                with self._lock:
                    while len(self._index_cache) >= self._max_archives:
                        self._index_cache.popitem(last=False)
                    self._index_cache[cache_key] = built
                    entry_map = built

        actual_name = entry_map.get(norm_target.lower())
        if not actual_name:
            # Fallback suffix lookup if relative nested prefix differs slightly
            target_tail = "/" + norm_target.lower()
            for lower_name, orig_name in entry_map.items():
                if lower_name.endswith(target_tail):
                    actual_name = orig_name
                    break
        if not actual_name:
            raise FileNotFoundError(f"ZIP entry not found: {entry_path}")

        with zipfile.ZipFile(archive_path, "r") as zf:
            return zf.read(actual_name)


def resolve_under_root(root_str: str, rel_path: str) -> Optional[Path]:
    if not root_str or not root_str.strip():
        return None
    root = Path(os.path.expanduser(root_str)).resolve()
    if not root.exists():
        return None
    cleaned = urllib.parse.unquote(rel_path or "").replace("\\", "/").lstrip("/")
    parts = [p for p in cleaned.split("/") if p and p != "."]
    if any(p == ".." for p in parts):
        return None
    candidate = (root / Path(*parts)).resolve() if parts else root
    try:
        candidate.relative_to(root)
    except ValueError:
        return None
    return candidate


class PriorityJob:
    def __init__(
        self,
        priority: int,
        seq: int,
        handler_sock: Optional[socket.socket],
        raw_bytes: bytes,
        params: Dict[str, Any],
    ):
        self.priority = priority
        self.seq = seq
        self.handler_sock = handler_sock
        self.raw_bytes = raw_bytes
        self.params = params
        self.done_event = threading.Event()
        self.result: Optional[Tuple[bytes, str, Dict[str, str]]] = None
        self.error: Optional[Exception] = None

    def __lt__(self, other: "PriorityJob") -> bool:
        if self.priority != other.priority:
            return self.priority < other.priority
        return self.seq < other.seq

    def is_client_disconnected(self) -> bool:
        sock = self.handler_sock
        if sock is None:
            return False
        try:
            rlist, _, xlist = select.select([sock], [], [sock], 0)
            if xlist:
                return True
            if rlist:
                peek = sock.recv(1, socket.MSG_PEEK)
                if peek == b"":
                    return True
        except Exception:
            return False
        return False


class InferenceWorkerCoordinator:
    """Single-GPU worker fed by a thread-safe PriorityQueue so current-page requests preempt preloaders."""

    def __init__(self, registry: ModelRegistry, pool: VRAMModelPool, engine: UpscaleEngine):
        self.registry = registry
        self.pool = pool
        self.engine = engine
        self._lock = threading.Lock()
        self._cv = threading.Condition(self._lock)
        self._heap: List[PriorityJob] = []
        self._seq = 0
        self._stopped = False
        self._worker = threading.Thread(target=self._run_loop, name="GPUInferenceWorker", daemon=True)
        self._worker.start()

    @property
    def queue_depth(self) -> int:
        with self._lock:
            return len(self._heap)

    def submit(
        self,
        raw_bytes: bytes,
        params: Dict[str, Any],
        priority: int,
        client_sock: Optional[socket.socket],
        timeout_sec: float = 90.0,
    ) -> Tuple[bytes, str, Dict[str, str]]:
        with self._lock:
            self._seq += 1
            job = PriorityJob(
                priority=int(priority),
                seq=self._seq,
                handler_sock=client_sock,
                raw_bytes=raw_bytes,
                params=params,
            )
            heapq.heappush(self._heap, job)
            self._cv.notify()

        if not job.done_event.wait(timeout=timeout_sec):
            raise TimeoutError("GPU inference timed out")
        if job.error is not None:
            raise job.error
        if job.result is None:
            raise RuntimeError("Empty inference result")
        return job.result

    def _run_loop(self) -> None:
        while True:
            with self._lock:
                while not self._heap and not self._stopped:
                    self._cv.wait(timeout=0.5)
                if self._stopped:
                    return
                job = heapq.heappop(self._heap)

            if job.is_client_disconnected():
                job.error = BrokenPipeError("Client cancelled/disconnected before GPU start")
                job.done_event.set()
                continue

            try:
                job.result = self._execute_job(job)
            except Exception as exc:
                traceback.print_exc()
                job.error = exc
            finally:
                job.done_event.set()

    def _execute_job(self, job: PriorityJob) -> Tuple[bytes, str, Dict[str, str]]:
        t0 = time.time()
        rgb = decode_image_bytes_to_rgb(job.raw_bytes)
        orig_h, orig_w = rgb.shape[:2]

        p = job.params
        requested_model = p.get("model")
        bw_model = p.get("bwModel")
        auto_route_bw = bool(p.get("autoRouteBW", False))
        ink_enhance = bool(p.get("inkEnhance", False))
        out_format = str(p.get("format", "webp"))
        quality = int(p.get("quality", 90))
        max_long_edge = int(p.get("maxLongEdge", 4096))
        max_pixels = int(p.get("maxPixels", 32_000_000))
        scale_mode = str(p.get("scaleMode", "native") or "native").strip().lower()
        if scale_mode not in ("native", "2x_quality", "2x_fast", "1x_restore"):
            scale_mode = "native"

        is_bw = False
        chosen_entry: Optional[ModelDescriptorEntry] = None
        if auto_route_bw and bw_model:
            is_bw = is_grayscale_manga_page(rgb)
            if is_bw:
                chosen_entry = self.registry.get(bw_model)

        if chosen_entry is None:
            chosen_entry = self.registry.get(requested_model)
        if chosen_entry is None:
            raise FileNotFoundError(
                f"No model found matching '{requested_model or 'default'}'. "
                "Please place .pth or .safetensors weights inside your configured model directory."
            )

        infer_input = rgb
        model_native_scale = max(1, int(chosen_entry.scale or 2))
        if scale_mode == "2x_fast" and model_native_scale > 2 and min(orig_w, orig_h) >= 320:
            # Pre-downscale input so 4x model outputs ~2x directly, reducing GPU compute by ~75%
            pre_ratio = 2.0 / float(model_native_scale)
            pre_w = max(64, int(round(orig_w * pre_ratio)))
            pre_h = max(64, int(round(orig_h * pre_ratio)))
            infer_input = resize_rgb_exact(rgb, pre_w, pre_h)

        out_rgb, applied_scale = self.engine.infer(infer_input, chosen_entry)
        if ink_enhance:
            out_rgb = apply_ink_enhance(out_rgb)

        effective_scale = applied_scale
        if scale_mode in ("2x_quality", "2x_fast"):
            out_rgb = resize_rgb_exact(out_rgb, orig_w * 2, orig_h * 2)
            effective_scale = 2
        elif scale_mode == "1x_restore":
            out_rgb = resize_rgb_exact(out_rgb, orig_w, orig_h)
            effective_scale = 1

        out_rgb, clamped = resize_rgb_if_needed(
            out_rgb,
            max_long_edge=max_long_edge,
            max_pixels=max_pixels,
        )
        out_h, out_w = out_rgb.shape[:2]
        encoded, mime_type = encode_rgb_to_bytes(out_rgb, fmt=out_format, quality=quality)

        elapsed_ms = int((time.time() - t0) * 1000)
        headers = {
            "X-Inference-Ms": str(elapsed_ms),
            "X-Applied-Model": urllib.parse.quote(chosen_entry.name),
            "X-Applied-Scale": str(effective_scale),
            "X-Scale-Mode": scale_mode,
            "X-Original-Size": f"{orig_w}x{orig_h}",
            "X-Output-Size": f"{out_w}x{out_h}",
            "X-Routed-BW": "1" if is_bw else "0",
            "X-Clamped-Output": "1" if clamped else "0",
        }
        return encoded, mime_type, headers


class AppRuntimeState:
    def __init__(self, config_path: Path):
        self.config_path = config_path
        self.cfg = load_config(config_path)
        self.registry = ModelRegistry(self.cfg.get("modelDirs", []))
        self.pool = VRAMModelPool(
            max_models=int(self.cfg.get("maxLoadedModels", 3)),
            prefer_fp16=bool(self.cfg.get("preferFP16", True)),
        )
        self.engine = UpscaleEngine(self.pool, self.cfg)
        self.coordinator = InferenceWorkerCoordinator(self.registry, self.pool, self.engine)
        self.zip_cache = ZipReadCache()

    def reload_config_values(self, new_cfg: Dict[str, Any]) -> None:
        self.cfg.update(new_cfg)
        save_config(self.config_path, self.cfg)
        self.registry.update_dirs(self.cfg.get("modelDirs", []))
        self.pool.max_models = max(1, int(self.cfg.get("maxLoadedModels", 3)))
        self.pool.prefer_fp16 = bool(self.cfg.get("preferFP16", True))
        self.engine.cfg = self.cfg


class ReusableThreadingHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class UpscalerHTTPHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = f"KedaPCUpscaler/{SERVER_VERSION}"

    state: AppRuntimeState  # Injected via subclass/attribute

    def log_message(self, format: str, *args: Any) -> None:
        msg = format % args
        print(f"[HTTP] {self.address_string()} - {msg}")

    def _send_json(self, code: int, payload: Any) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_html(self, code: int, body_str: str) -> None:
        body = body_str.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _check_auth(self) -> bool:
        token = str(self.state.cfg.get("token", "") or "").strip()
        if not token:
            return True
        auth = self.headers.get("Authorization", "")
        if auth == f"Bearer {token}" or self.headers.get("X-Access-Token", "") == token:
            return True
        self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "Invalid or missing Bearer token"})
        return False

    def _read_body(self, max_bytes: int = 40 * 1024 * 1024) -> bytes:
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0:
            return b""
        if length > max_bytes:
            raise ValueError(f"Payload too large ({length} bytes)")
        return self.rfile.read(length)

    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        route = parsed.path

        if route == "/" or route == "/dashboard":
            self._handle_dashboard()
            return
        if route == "/v1/health":
            if not self._check_auth():
                return
            self._handle_health()
            return
        if route == "/v1/models":
            if not self._check_auth():
                return
            self._handle_models(parsed.query)
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Unknown endpoint: {route}"})

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        route = parsed.path

        if route == "/dashboard/save":
            self._handle_dashboard_save()
            return
        if not self._check_auth():
            return

        if route == "/v1/upscale":
            self._handle_upscale_bytes(parsed.query)
            return
        if route == "/v1/upscale-dav":
            self._handle_upscale_dav()
            return
        if route == "/v1/models/rescan":
            count = self.state.registry.scan()
            self._send_json(HTTPStatus.OK, {"ok": True, "count": count})
            return
        if route == "/v1/vram/clear":
            self.state.pool.clear()
            self._send_json(HTTPStatus.OK, {"ok": True})
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": f"Unknown endpoint: {route}"})

    def _handle_health(self) -> None:
        cuda_ok = torch.cuda.is_available()
        gpu_name = "CPU Fallback"
        vram_total_mb = 0
        vram_free_mb = 0
        if cuda_ok:
            try:
                gpu_name = torch.cuda.get_device_name(0)
                free_b, total_b = torch.cuda.mem_get_info(0)
                vram_free_mb = int(free_b // (1024 * 1024))
                vram_total_mb = int(total_b // (1024 * 1024))
            except Exception:
                pass

        comic_root = str(self.state.cfg.get("comicRoot", "") or "").strip()
        dav_ok = bool(comic_root and Path(os.path.expanduser(comic_root)).exists())
        loaded_names = self.state.pool.loaded_names()
        model_count = len(self.state.registry.list_payload(self.state.pool.loaded_ids()))

        self._send_json(HTTPStatus.OK, {
            "ok": True,
            "serverVersion": SERVER_VERSION,
            "gpu": gpu_name,
            "cudaAvailable": cuda_ok,
            "spandrelAvailable": HAS_SPANDREL,
            "vramTotalMB": vram_total_mb,
            "vramFreeMB": vram_free_mb,
            "loadedModels": loaded_names,
            "modelCount": model_count,
            "queueDepth": self.state.coordinator.queue_depth,
            "davRootConfigured": dav_ok,
            "lanIPs": get_lan_ips(),
        })

    def _handle_models(self, query_str: str) -> None:
        qs = urllib.parse.parse_qs(query_str)
        if qs.get("rescan", ["0"])[0] == "1":
            self.state.registry.scan()
        models = self.state.registry.list_payload(self.state.pool.loaded_ids())
        self._send_json(HTTPStatus.OK, {
            "ok": True,
            "count": len(models),
            "models": models,
        })

    def _handle_upscale_bytes(self, query_str: str) -> None:
        try:
            raw_bytes = self._read_body()
            if not raw_bytes:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Empty image body"})
                return
            qs = urllib.parse.parse_qs(query_str)

            def opt(hdr: str, qk: str, default: Any = None) -> Any:
                if hdr in self.headers:
                    return self.headers.get(hdr)
                if qk in qs and qs[qk]:
                    return qs[qk][0]
                return default

            priority = int(opt("X-Priority", "priority", 0))
            params = {
                "model": urllib.parse.unquote(str(opt("X-Model-Id", "model", "") or "")),
                "bwModel": urllib.parse.unquote(str(opt("X-BW-Model-Id", "bwModel", "") or "")),
                "autoRouteBW": str(opt("X-Auto-Route-BW", "autoRouteBW", "0")).lower() in ("1", "true", "yes"),
                "inkEnhance": str(opt("X-Ink-Enhance", "inkEnhance", "0")).lower() in ("1", "true", "yes"),
                "format": str(opt("X-Output-Format", "format", "webp")),
                "quality": int(opt("X-Output-Quality", "quality", 90)),
                "maxLongEdge": int(opt("X-Max-Long-Edge", "maxLongEdge", self.state.cfg.get("defaultMaxLongEdge", 4096))),
                "maxPixels": int(opt("X-Max-Pixels", "maxPixels", self.state.cfg.get("defaultMaxPixels", 32000000))),
                "scaleMode": str(opt("X-Target-Scale-Mode", "scaleMode", "native")),
            }

            encoded, mime_type, extra_headers = self.state.coordinator.submit(
                raw_bytes=raw_bytes,
                params=params,
                priority=priority,
                client_sock=self.connection,
            )
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", mime_type)
            self.send_header("Content-Length", str(len(encoded)))
            for k, v in extra_headers.items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(encoded)
            role = "PRELOAD" if priority > 0 else "CURRENT"
            model_disp = urllib.parse.unquote(extra_headers.get("X-Applied-Model", ""))
            scale_disp = extra_headers.get("X-Scale-Mode", "native")
            print(
                f"[GPU] [{role}] upload {extra_headers.get('X-Original-Size', '?')} -> "
                f"{extra_headers.get('X-Output-Size', '?')} ({scale_disp}) | {model_disp} | {extra_headers.get('X-Inference-Ms', '?')}ms",
                flush=True,
            )
        except BrokenPipeError:
            pass
        except FileNotFoundError as exc:
            print(f"[404] {exc}")
            self._send_json(HTTPStatus.NOT_FOUND, {"error": str(exc)})
        except Exception as exc:
            print(f"[500] /v1/upscale failed: {exc}")
            self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

    def _handle_upscale_dav(self) -> None:
        try:
            body = self._read_body(max_bytes=256 * 1024)
            req_json = json.loads(body.decode("utf-8"))
            remote_path = str(req_json.get("remotePath", "") or "")
            zip_entry = req_json.get("zipEntry")
            comic_root = str(self.state.cfg.get("comicRoot", "") or "")

            resolved = resolve_under_root(comic_root, remote_path)
            if resolved is None or not resolved.exists():
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "not_found_on_disk"})
                return

            if zip_entry:
                if not resolved.is_file():
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": "archive_not_file"})
                    return
                raw_bytes = self.state.zip_cache.read_entry(resolved, str(zip_entry))
            else:
                if not resolved.is_file():
                    self._send_json(HTTPStatus.NOT_FOUND, {"error": "image_not_file"})
                    return
                raw_bytes = resolved.read_bytes()

            priority = int(req_json.get("priority", 0))
            params = {
                "model": req_json.get("model", ""),
                "bwModel": req_json.get("bwModel", ""),
                "autoRouteBW": bool(req_json.get("autoRouteBW", False)),
                "inkEnhance": bool(req_json.get("inkEnhance", False)),
                "format": str(req_json.get("format", "webp")),
                "quality": int(req_json.get("quality", 90)),
                "maxLongEdge": int(req_json.get("maxLongEdge", self.state.cfg.get("defaultMaxLongEdge", 4096))),
                "maxPixels": int(req_json.get("maxPixels", self.state.cfg.get("defaultMaxPixels", 32000000))),
                "scaleMode": str(req_json.get("scaleMode", "native")),
            }

            encoded, mime_type, extra_headers = self.state.coordinator.submit(
                raw_bytes=raw_bytes,
                params=params,
                priority=priority,
                client_sock=self.connection,
            )
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", mime_type)
            self.send_header("Content-Length", str(len(encoded)))
            extra_headers["X-Direct-Disk-Read"] = "1"
            for k, v in extra_headers.items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(encoded)
            role = "PRELOAD" if priority > 0 else "CURRENT"
            model_disp = urllib.parse.unquote(extra_headers.get("X-Applied-Model", ""))
            scale_disp = extra_headers.get("X-Scale-Mode", "native")
            print(
                f"[GPU] [{role}] disk-read {extra_headers.get('X-Original-Size', '?')} -> "
                f"{extra_headers.get('X-Output-Size', '?')} ({scale_disp}) | {model_disp} | {extra_headers.get('X-Inference-Ms', '?')}ms",
                flush=True,
            )
        except BrokenPipeError:
            pass
        except FileNotFoundError as exc:
            print(f"[404] {exc}")
            self._send_json(HTTPStatus.NOT_FOUND, {"error": str(exc)})
        except Exception as exc:
            print(f"[500] /v1/upscale failed: {exc}")
            self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

    def _handle_dashboard(self) -> None:
        cfg = self.state.cfg
        cuda_ok = torch.cuda.is_available()
        gpu = torch.cuda.get_device_name(0) if cuda_ok else "CPU"
        vram_text = "-"
        if cuda_ok:
            try:
                free_b, total_b = torch.cuda.mem_get_info(0)
                vram_text = f"{free_b // (1024*1024)} / {total_b // (1024*1024)} MB free"
            except Exception:
                pass

        models = self.state.registry.list_payload(self.state.pool.loaded_ids())
        lan_ips = get_lan_ips()
        port = cfg.get("port", 9090)
        urls_html = "".join(f"<li><code>http://{html.escape(ip)}:{port}</code></li>" for ip in lan_ips) or "<li><code>http://127.0.0.1:" + str(port) + "</code></li>"
        model_rows = "".join(
            f"<tr><td>{html.escape(m['name'])}</td><td>{html.escape(m['architecture'])}</td>"
            f"<td>{m['scale']}x</td><td>{m['sizeMB']} MB</td>"
            f"<td>{'已加载显存' if m['loadedInVRAM'] else '待命'}</td></tr>"
            for m in models
        ) or "<tr><td colspan='5'>暂未扫描到 .pth / .safetensors 模型，请在上方填写 chaiNNer 模型文件夹路径并保存</td></tr>"

        model_dirs_str = "\n".join(cfg.get("modelDirs", []))
        comic_root = str(cfg.get("comicRoot", "") or "")
        token = str(cfg.get("token", "") or "")
        max_loaded = int(cfg.get("maxLoadedModels", 3))
        prefer_fp16 = bool(cfg.get("preferFP16", True))

        page = f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>KedaOnlineReader · PC 显卡超分控制台</title>
<style>
  body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; max-width: 920px; margin: 28px auto; padding: 0 18px; background: #0f1115; color: #e6e9ef; }}
  .card {{ background: #181c24; border: 1px solid #282f3d; border-radius: 12px; padding: 18px 20px; margin-bottom: 16px; }}
  h1 {{ font-size: 20px; margin: 0 0 8px; }}
  h2 {{ font-size: 16px; margin: 0 0 12px; color: #8be9fd; }}
  label {{ display: block; font-size: 13px; margin: 10px 0 4px; color: #a7b1c2; }}
  input[type=text], input[type=number], textarea {{ width: 100%; box-sizing: border-box; background: #0d1016; color: #f8f8f2; border: 1px solid #303848; border-radius: 8px; padding: 8px 10px; font-family: Consolas, monospace; font-size: 13px; }}
  button {{ background: #2b7fff; color: #fff; border: 0; border-radius: 8px; padding: 9px 16px; font-weight: 600; cursor: pointer; margin-top: 12px; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
  th, td {{ text-align: left; padding: 8px 6px; border-bottom: 1px solid #252b37; }}
  code {{ background: #232936; padding: 2px 6px; border-radius: 5px; color: #50fa7b; }}
  .badge {{ display: inline-block; padding: 3px 8px; border-radius: 999px; font-size: 12px; background: #1d3557; color: #90e0ef; margin-right: 8px; }}
</style>
</head>
<body>
  <div class="card">
    <h1>KedaOnlineReader · PC 显卡超分网关 v{SERVER_VERSION}</h1>
    <div>
      <span class="badge">GPU: {html.escape(gpu)}</span>
      <span class="badge">显存: {html.escape(vram_text)}</span>
      <span class="badge">Spandrel: {'可用' if HAS_SPANDREL else '未检测到'}</span>
      <span class="badge">队列: {self.state.coordinator.queue_depth}</span>
    </div>
    <p style="font-size:13px;color:#9aa5b8;margin-top:12px;">手机 App「设置 → PC 显卡算力」可填入下方任意局域网地址（若已连接 WebDAV，点「从 WebDAV 自动导入主机」即可仅改端口 <code>{port}</code>）：</p>
    <ul>{urls_html}</ul>
  </div>

  <div class="card">
    <h2>目录与运行参数设置</h2>
    <form method="post" action="/dashboard/save">
      <label>chaiNNer 模型目录（每行一个路径，支持递归扫描 .pth / .safetensors）</label>
      <textarea name="modelDirs" rows="3">{html.escape(model_dirs_str)}</textarea>

      <label>WebDAV / chfsgui 漫画本地根目录（填同一目录可开启 0 上传硬盘直读，留空也可正常走传图模式）</label>
      <input type="text" name="comicRoot" value="{html.escape(comic_root)}" placeholder="例如 D:\\MangaLibrary" />

      <label>访问密钥 Token（留空不校验；若映射公网强烈建议设置）</label>
      <input type="text" name="token" value="{html.escape(token)}" placeholder="可选安全密钥" />

      <label>最多同时常驻显存的模型数（RTX 3060 12G 推荐 2~3 个）</label>
      <input type="number" name="maxLoadedModels" min="1" max="6" value="{max_loaded}" />

      <label style="margin-top:12px;">
        <input type="checkbox" name="preferFP16" value="1" {'checked' if prefer_fp16 else ''} /> 启用 FP16 半精度推理（RTX 3060 提速 2 倍，显存减半）
      </label>

      <button type="submit">保存设置并立即重新扫描模型</button>
    </form>
  </div>

  <div class="card">
    <h2>已识别的本地模型库（共 {len(models)} 个）</h2>
    <table>
      <thead><tr><th>模型名</th><th>架构</th><th>倍率</th><th>体积</th><th>状态</th></tr></thead>
      <tbody>{model_rows}</tbody>
    </table>
  </div>
</body>
</html>"""
        self._send_html(HTTPStatus.OK, page)

    def _handle_dashboard_save(self) -> None:
        raw = self._read_body(max_bytes=256 * 1024).decode("utf-8", errors="replace")
        form = urllib.parse.parse_qs(raw)
        model_dirs_raw = form.get("modelDirs", [""])[0]
        model_dirs = [line.strip() for line in model_dirs_raw.splitlines() if line.strip()]
        comic_root = form.get("comicRoot", [""])[0].strip()
        token = form.get("token", [""])[0].strip()
        try:
            max_loaded = max(1, min(6, int(form.get("maxLoadedModels", ["3"])[0])))
        except ValueError:
            max_loaded = 3
        prefer_fp16 = "preferFP16" in form

        self.state.reload_config_values({
            "modelDirs": model_dirs,
            "comicRoot": comic_root,
            "token": token,
            "maxLoadedModels": max_loaded,
            "preferFP16": prefer_fp16,
        })
        self.send_response(HTTPStatus.SEE_OTHER)
        self.send_header("Location", "/")
        self.send_header("Content-Length", "0")
        self.end_headers()


def main() -> int:
    parser = argparse.ArgumentParser(description="KedaOnlineReader PC GPU Upscaler Sidecar")
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG_PATH, help="Path to config.json")
    parser.add_argument("--port", type=int, default=0, help="Override HTTP port")
    parser.add_argument("--model-dir", action="append", default=[], help="Additional model directory")
    parser.add_argument("--comic-root", type=str, default="", help="WebDAV/chfsgui local comic root directory")
    args = parser.parse_args()

    state = AppRuntimeState(args.config)
    if args.port > 0:
        state.cfg["port"] = args.port
    if args.model_dir:
        existing = state.cfg.get("modelDirs", [])
        state.cfg["modelDirs"] = list(dict.fromkeys([*args.model_dir, *existing]))
        state.registry.update_dirs(state.cfg["modelDirs"])
    if args.comic_root:
        state.cfg["comicRoot"] = args.comic_root

    if not args.config.exists():
        save_config(args.config, state.cfg)

    class BoundHandler(UpscalerHTTPHandler):
        pass

    BoundHandler.state = state

    host = str(state.cfg.get("host", "0.0.0.0"))
    port = int(state.cfg.get("port", 9090))
    httpd = ReusableThreadingHTTPServer((host, port), BoundHandler)

    gpu_info = torch.cuda.get_device_name(0) if torch.cuda.is_available() else "CPU Only"
    print("=" * 62)
    print(f"KedaOnlineReader PC GPU Upscaler Server v{SERVER_VERSION}")
    print(f"GPU       : {gpu_info}")
    print(f"Models    : {len(state.registry.list_payload(set()))} detected")
    print(f"ComicRoot : {state.cfg.get('comicRoot') or '(not set - Mode B upload still works)'}")
    print(f"Dashboard : http://127.0.0.1:{port}/")
    for ip in get_lan_ips():
        print(f"LAN URL   : http://{ip}:{port}")
    print("=" * 62)

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down...")
        httpd.shutdown()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
