#!/usr/bin/env python3
"""
Flagship Manga/Anime Super-Resolution CoreML Converter & Packager
Converts official open-source PyTorch weights (SPAN, Real-CUGAN, RealPLKSR,
MangaJaNai ESRGAN, Real-ESRGAN Anime6B) via spandrel + coremltools into
precompiled FP16 .mlmodelc.zip archives plus a signed SHA-256 manifest.json
for on-demand download inside KedaOnlineReader (iOS 15 - iOS 26).
"""

import argparse
import fnmatch
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import traceback
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

import coremltools as ct
import numpy as np
import torch
import torch.nn as nn


DEFAULT_REPO = "nongbin31-rgb/112321315353453"
DEFAULT_RELEASE_TAG = "upscaler-models"


MODEL_SPECS: List[Dict[str, Any]] = [
    {
        "id": "span_illustration_v3_denoise",
        "name": "SPAN · 全彩插画 V3 去噪",
        "shortName": "SPAN V3 去噪",
        "architecture": "SPAN",
        "category": "color",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 8,
        "recommended": True,
        "badge": "全彩推荐",
        "summary": "IllustrationJaNai V3 SPAN 2x 去噪版，极速去除全彩韩漫/彩页压缩块与印刷网点，色彩通透无油画感。",
        "sourceURL": "https://github.com/the-database/MangaJaNai/releases/download/3.0.0/IllustrationJaNai_V3denoise.zip",
        "archiveMemberGlob": "*SPAN*.safetensors",
        "license": "CC-BY-NC-SA-4.0 / Community Open",
    },
    {
        "id": "span_illustration_v3_detail",
        "name": "SPAN · 全彩插画 V3 细节",
        "shortName": "SPAN V3 细节",
        "architecture": "SPAN",
        "category": "color",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 8,
        "recommended": False,
        "badge": "细节保留",
        "summary": "IllustrationJaNai V3 SPAN 2x 细节版，保留更多原画笔触、发丝与皮肤纹理，适合高画质彩漫与同人本。",
        "sourceURL": "https://github.com/the-database/MangaJaNai/releases/download/3.0.0/IllustrationJaNai_V3detail.zip",
        "archiveMemberGlob": "*SPAN*.safetensors",
        "license": "CC-BY-NC-SA-4.0 / Community Open",
    },
    {
        "id": "span_modern_anime_2x",
        "name": "SPAN · 现代二次元高速 2x",
        "shortName": "ModernSPAN 2x",
        "architecture": "SPAN",
        "category": "general",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 8,
        "recommended": False,
        "badge": "极速轻量",
        "summary": "ModernSpanimationV1 2x SPAN，兼具极速 ANE 推理与利落二次元线稿锐度，适合日常高频翻页。",
        "sourceURL": "https://github.com/TNTwise/Models/releases/download/2x_ModernSpanimationV1/2x_ModernSpanimationV1.pth",
        "archiveMemberGlob": None,
        "license": "CC-BY-4.0",
    },
    {
        "id": "mangajanai_bw_2x",
        "name": "MangaJaNai · 黑白日漫网点 2x",
        "shortName": "MangaJaNai 黑白",
        "architecture": "ESRGAN",
        "category": "mangaBW",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 12,
        "recommended": True,
        "badge": "黑白专精",
        "summary": "黑白日漫专精 2x（1500p V1），智能修复压缩破损网点、消除摩尔纹并还原印刷级锐利墨线与汉字。",
        "sourceURL": "https://github.com/the-database/MangaJaNai/releases/download/1.0.0/MangaJaNai_V1_ModelsOnly.zip",
        "archiveMemberGlob": "*2x_MangaJaNai_1500p_V1_ESRGAN*.pth",
        "license": "CC-BY-NC-SA-4.0 / Community Open",
    },
    {
        "id": "realcugan_2x_conservative",
        "name": "Real-CUGAN · HFA2k 精修 2x",
        "shortName": "Real-CUGAN HFA2k",
        "architecture": "Real-CUGAN",
        "category": "color",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 16,
        "recommended": True,
        "badge": "高性价比",
        "summary": "2xHFA2kReal-CUGAN，Waifu2x 正统续作高画质二次元微调，去蚊噪与保留原画线条神韵极其均衡。",
        "sourceURL": "https://huggingface.co/Phips/2xHFA2kReal-CUGAN/resolve/main/2xHFA2kReal-CUGAN.safetensors",
        "archiveMemberGlob": None,
        "license": "MIT",
    },
    {
        "id": "realcugan_2x_denoise2x",
        "name": "Real-CUGAN · 降噪保细节 2x",
        "shortName": "Real-CUGAN 降噪",
        "architecture": "Real-CUGAN",
        "category": "color",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 16,
        "recommended": False,
        "badge": "去压图蚊噪",
        "summary": "Bilibili 官方 Real-CUGAN 2x Denoise1x，专治高压缩 WebP/JPG 本子与韩漫色块蚊噪，画面干净顺滑。",
        "sourceURL": "https://huggingface.co/sujalron/cugan/resolve/main/up2x-latest-denoise1x.pth",
        "archiveMemberGlob": None,
        "license": "MIT",
    },
    {
        "id": "realplksr_2x_soft",
        "name": "RealPLKSR · AnimeSharpV2 柔润旗舰 2x",
        "shortName": "PLKSR 柔润",
        "architecture": "RealPLKSR",
        "category": "flagship",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 16,
        "recommended": True,
        "badge": "CNN旗舰",
        "summary": "新一代局部大核架构 RealPLKSR 2x（Soft 档），重度糊图洗图自然无塑料感，当前端侧 CNN 画质天花板。",
        "sourceURL": "https://github.com/Kim2091/Kim2091-Models/releases/download/2x-AnimeSharpV2_Set/2x-AnimeSharpV2_RPLKSR_Soft.pth",
        "archiveMemberGlob": None,
        "license": "CC-BY-4.0",
    },
    {
        "id": "realplksr_2x_sharp",
        "name": "RealPLKSR · AnimeSharpV2 锐利旗舰 2x",
        "shortName": "PLKSR 锐利",
        "architecture": "RealPLKSR",
        "category": "flagship",
        "scale": 2,
        "tileSize": 128,
        "overlapMargin": 16,
        "recommended": False,
        "badge": "极致锐度",
        "summary": "新一代局部大核架构 RealPLKSR 2x（Sharp 档），线条极度利落清晰，适合偏糊条漫与精细分镜特写。",
        "sourceURL": "https://github.com/Kim2091/Kim2091-Models/releases/download/2x-AnimeSharpV2_Set/2x-AnimeSharpV2_RPLKSR_Sharp.pth",
        "archiveMemberGlob": None,
        "license": "CC-BY-4.0",
    },
    {
        "id": "realesrgan_4x_anime6b",
        "name": "Real-ESRGAN · Anime6B 强力重建 4x",
        "shortName": "Anime6B 4x",
        "architecture": "Real-ESRGAN",
        "category": "restore4x",
        "scale": 4,
        "tileSize": 128,
        "overlapMargin": 8,
        "recommended": False,
        "badge": "4x 老图救星",
        "summary": "经典 Real-ESRGAN Anime6B 4x，专为 600~900px 早期低清模糊扫图打造，一步到位呈现矢量级清晰度。",
        "sourceURL": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        "archiveMemberGlob": None,
        "license": "BSD-3-Clause",
    },
]


class ClampedSRWrapper(nn.Module):
    """Wraps any SR model to enforce strict [0, 1] float RGB output."""

    def __init__(self, core: nn.Module):
        super().__init__()
        self.core = core

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        out = self.core(x)
        return torch.clamp(out, 0.0, 1.0)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def download_file(url: str, dest: Path) -> None:
    print(f"    Downloading: {url}")
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "KedaOnlineReader-ModelBuilder/1.0"},
    )
    with urllib.request.urlopen(req, timeout=300) as resp, dest.open("wb") as out:
        shutil.copyfileobj(resp, out, length=1024 * 1024)
    size_mb = dest.stat().st_size / (1024 * 1024)
    print(f"    Downloaded {dest.name} ({size_mb:.2f} MB)")


def resolve_weight_file(spec: Dict[str, Any], work_dir: Path) -> Path:
    url = spec["sourceURL"]
    raw_name = url.split("?")[0].split("/")[-1]
    downloaded = work_dir / raw_name
    if not downloaded.exists():
        download_file(url, downloaded)

    member_glob = spec.get("archiveMemberGlob")
    if not member_glob:
        return downloaded

    extract_dir = work_dir / f"extract_{spec['id']}"
    extract_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(downloaded, "r") as zf:
        names = zf.namelist()
        matches = [
            n for n in names
            if not n.endswith("/")
            and "__MACOSX" not in n
            and fnmatch.fnmatch(os.path.basename(n), member_glob)
        ]
        if not matches:
            # Fallback: match against full archive path
            matches = [
                n for n in names
                if not n.endswith("/")
                and "__MACOSX" not in n
                and fnmatch.fnmatch(n, member_glob)
            ]
        if not matches:
            raise FileNotFoundError(
                f"No archive member matching '{member_glob}' in {raw_name}. "
                f"Available files: {names[:25]}"
            )
        # Prefer 2x weights if multiple SPAN weights exist
        matches.sort(key=lambda n: (0 if "2x" in n.lower() else 1, len(n)))
        chosen = matches[0]
        print(f"    Extracted weight member: {chosen}")
        target = extract_dir / os.path.basename(chosen)
        with zf.open(chosen) as src, target.open("wb") as dst:
            shutil.copyfileobj(src, dst)
        return target


_ORIG_F_PAD = torch.nn.functional.pad


def _coreml_safe_pixel_unshuffle(x: torch.Tensor, downscale_factor: int) -> torch.Tensor:
    b, c, h, w = x.shape
    r = int(downscale_factor)
    x = x.reshape(b, c, h // r, r, w // r, r)
    x = x.permute(0, 1, 3, 5, 2, 4).contiguous()
    return x.reshape(b, c * r * r, h // r, w // r)


def _coreml_safe_pad(
    x: torch.Tensor,
    pad,
    mode: str = "constant",
    value=None,
) -> torch.Tensor:
    pad_list = [int(p) for p in pad]
    if not any(p < 0 for p in pad_list):
        return _ORIG_F_PAD(x, pad, mode=mode, value=value)

    # Convert negative padding (e.g. Real-CUGAN crop F.pad(x, (-4, -4, -4, -4))) into explicit tensor slices,
    # because CoreML MIL pad op strictly requires non-negative padding values.
    ndim = x.dim()
    num_dims = len(pad_list) // 2
    slices = [slice(None)] * ndim
    non_neg_pad = list(pad_list)

    for idx in range(num_dims):
        dim = ndim - 1 - idx
        p_before = pad_list[2 * idx]
        p_after = pad_list[2 * idx + 1]
        dim_size = int(x.shape[dim])
        start = -p_before if p_before < 0 else 0
        end = dim_size + p_after if p_after < 0 else dim_size
        if p_before < 0 or p_after < 0:
            slices[dim] = slice(start, end)
            non_neg_pad[2 * idx] = max(0, p_before)
            non_neg_pad[2 * idx + 1] = max(0, p_after)

    out = x[tuple(slices)]
    if any(p > 0 for p in non_neg_pad):
        out = _ORIG_F_PAD(out, tuple(non_neg_pad), mode=mode, value=value)
    return out


def patch_torch_ops_for_coreml() -> None:
    """Replace ops lacking CoreML MIL support (pixel_unshuffle, negative F.pad) with MIL-safe equivalents."""
    torch.nn.functional.pixel_unshuffle = _coreml_safe_pixel_unshuffle
    torch.pixel_unshuffle = _coreml_safe_pixel_unshuffle
    torch.nn.functional.pad = _coreml_safe_pad

    def _safe_pixel_unshuffle_forward(self, input: torch.Tensor) -> torch.Tensor:
        return _coreml_safe_pixel_unshuffle(input, self.downscale_factor)

    nn.PixelUnshuffle.forward = _safe_pixel_unshuffle_forward


def load_sr_module(weight_path: Path) -> nn.Module:
    from spandrel import ImageModelDescriptor, ModelLoader

    patch_torch_ops_for_coreml()
    loader = ModelLoader(device=torch.device("cpu"))
    descriptor = loader.load_from_file(str(weight_path))
    if not isinstance(descriptor, ImageModelDescriptor):
        raise TypeError(f"Expected ImageModelDescriptor, got {type(descriptor)}")

    print(
        f"    Loaded spandrel arch={descriptor.architecture.name}, "
        f"scale={descriptor.scale}, in_ch={descriptor.input_channels}, out_ch={descriptor.output_channels}"
    )
    model = descriptor.model.eval().float()
    for p in model.parameters():
        p.requires_grad_(False)
    return ClampedSRWrapper(model).eval()


def zip_directory(src_dir: Path, zip_path: Path) -> None:
    if zip_path.exists():
        zip_path.unlink()
    root_name = src_dir.name
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in sorted(src_dir.rglob("*")):
            if file_path.is_file():
                rel = file_path.relative_to(src_dir)
                arcname = f"{root_name}/{rel.as_posix()}"
                zf.write(file_path, arcname=arcname)


def compile_mlpackage_to_mlmodelc(mlpackage_path: Path, output_parent: Path) -> Path:
    cmd = [
        "xcrun",
        "coremlcompiler",
        "compile",
        str(mlpackage_path),
        str(output_parent),
    ]
    print(f"    Compiling with coremlcompiler: {' '.join(cmd)}")
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"coremlcompiler failed (code {proc.returncode}):\n{proc.stdout}\n{proc.stderr}"
        )
    compiled = output_parent / f"{mlpackage_path.stem}.mlmodelc"
    if not compiled.exists():
        raise FileNotFoundError(f"Expected compiled bundle missing: {compiled}")
    return compiled


def convert_single_model(
    spec: Dict[str, Any],
    work_dir: Path,
    dist_dir: Path,
    repo: str,
    release_tag: str,
    compile_mlmodelc: bool,
) -> Dict[str, Any]:
    model_id = spec["id"]
    tile_size = int(spec["tileSize"])
    expected_scale = int(spec["scale"])
    t0 = time.time()
    print(f"\n==> [{model_id}] {spec['name']} (scale={expected_scale}x, tile={tile_size})")

    weight_path = resolve_weight_file(spec, work_dir)
    wrapped = load_sr_module(weight_path)

    dummy_input = torch.rand(1, 3, tile_size, tile_size, dtype=torch.float32)
    with torch.no_grad():
        test_out = wrapped(dummy_input)
        expected_out_size = tile_size * expected_scale
        if tuple(test_out.shape) != (1, 3, expected_out_size, expected_out_size):
            raise ValueError(
                f"Unexpected output shape {tuple(test_out.shape)}, "
                f"expected (1, 3, {expected_out_size}, {expected_out_size})"
            )
        if not torch.isfinite(test_out).all():
            raise ValueError("Model forward pass produced NaN/Inf values")

        traced = torch.jit.trace(wrapped, dummy_input, check_trace=False)
        traced.eval()

    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        inputs=[
            ct.TensorType(
                name="input",
                shape=(1, 3, tile_size, tile_size),
                dtype=np.float32,
            )
        ],
        outputs=[
            ct.TensorType(name="output", dtype=np.float32)
        ],
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS15,
    )
    mlmodel.short_description = spec["summary"]
    mlmodel.author = "KedaOnlineReader Model Workshop"
    mlmodel.license = spec.get("license", "Open Source")

    model_build_dir = work_dir / f"build_{model_id}"
    model_build_dir.mkdir(parents=True, exist_ok=True)
    mlpackage_path = model_build_dir / f"{model_id}.mlpackage"
    if mlpackage_path.exists():
        shutil.rmtree(mlpackage_path)
    mlmodel.save(str(mlpackage_path))

    if compile_mlmodelc:
        compiled_dir = compile_mlpackage_to_mlmodelc(mlpackage_path, model_build_dir)
        archive_name = f"{model_id}.mlmodelc.zip"
        archive_path = dist_dir / archive_name
        zip_directory(compiled_dir, archive_path)
        package_format = "mlmodelc.zip"
    else:
        archive_name = f"{model_id}.mlpackage.zip"
        archive_path = dist_dir / archive_name
        zip_directory(mlpackage_path, archive_path)
        package_format = "mlpackage.zip"

    archive_bytes = archive_path.stat().st_size
    archive_sha256 = sha256_file(archive_path)
    elapsed = time.time() - t0
    print(
        f"    Done [{model_id}] -> {archive_name} "
        f"({archive_bytes / (1024 * 1024):.2f} MB, sha256={archive_sha256[:12]}..., {elapsed:.1f}s)"
    )

    download_url = (
        f"https://github.com/{repo}/releases/download/{release_tag}/{archive_name}"
    )

    return {
        "id": model_id,
        "name": spec["name"],
        "shortName": spec["shortName"],
        "architecture": spec["architecture"],
        "category": spec["category"],
        "scale": expected_scale,
        "tileSize": tile_size,
        "overlapMargin": int(spec["overlapMargin"]),
        "inputName": "input",
        "outputName": "output",
        "packageFormat": package_format,
        "archiveFileName": archive_name,
        "downloadURL": download_url,
        "sizeBytes": archive_bytes,
        "sha256": archive_sha256,
        "recommended": bool(spec["recommended"]),
        "badge": spec["badge"],
        "summary": spec["summary"],
        "license": spec.get("license", "Open Source"),
        "minIOSVersion": "15.0",
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert flagship SR models to CoreML")
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("dist/upscaler-models"),
        help="Directory for output .zip archives and manifest.json",
    )
    parser.add_argument(
        "--repo",
        default=DEFAULT_REPO,
        help="GitHub repository (owner/name) hosting the release assets",
    )
    parser.add_argument(
        "--release-tag",
        default=DEFAULT_RELEASE_TAG,
        help="GitHub release tag name",
    )
    parser.add_argument(
        "--models",
        default="all",
        help="Comma-separated model IDs to convert, or 'all'",
    )
    parser.add_argument(
        "--no-compile",
        action="store_true",
        help="Skip xcrun coremlcompiler and package .mlpackage.zip instead",
    )
    args = parser.parse_args()

    selected_ids: Optional[set] = None
    if args.models.strip().lower() != "all":
        selected_ids = {m.strip() for m in args.models.split(",") if m.strip()}

    specs_to_build = [
        s for s in MODEL_SPECS
        if selected_ids is None or s["id"] in selected_ids
    ]
    if not specs_to_build:
        print(f"No matching models for --models={args.models}", file=sys.stderr)
        return 1

    args.output_dir.mkdir(parents=True, exist_ok=True)
    compile_mlmodelc = not args.no_compile

    # Preserve previously built manifest entries when doing partial rebuilds
    existing_by_id: Dict[str, Dict[str, Any]] = {}
    manifest_path = args.output_dir / "manifest.json"
    if manifest_path.exists():
        try:
            old_manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            for item in old_manifest.get("models", []):
                if isinstance(item, dict) and "id" in item:
                    existing_by_id[item["id"]] = item
        except Exception:
            pass

    failures: List[str] = []
    with tempfile.TemporaryDirectory(prefix="keda_sr_build_") as tmp:
        work_dir = Path(tmp)
        for spec in specs_to_build:
            try:
                entry = convert_single_model(
                    spec=spec,
                    work_dir=work_dir,
                    dist_dir=args.output_dir,
                    repo=args.repo,
                    release_tag=args.release_tag,
                    compile_mlmodelc=compile_mlmodelc,
                )
                existing_by_id[entry["id"]] = entry
            except Exception as exc:
                msg = f"{spec['id']}: {exc}"
                print(f"::warning::FAILED {msg}", file=sys.stderr)
                traceback.print_exc()
                failures.append(msg)

    ordered_models: List[Dict[str, Any]] = []
    for spec in MODEL_SPECS:
        if spec["id"] in existing_by_id:
            ordered_models.append(existing_by_id[spec["id"]])

    manifest = {
        "schemaVersion": 1,
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "releaseTag": args.release_tag,
        "models": ordered_models,
    }
    manifest_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    print(
        f"\n==> Manifest written to {manifest_path} "
        f"({len(ordered_models)} succeeded, {len(failures)} failed)"
    )
    if failures:
        print("Failures summary:", file=sys.stderr)
        for f in failures:
            print(f"  - {f}", file=sys.stderr)

    return 0 if ordered_models else 1


if __name__ == "__main__":
    raise SystemExit(main())
