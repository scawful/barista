#!/usr/bin/env python3
"""Barista Suite Local AI Enhancement & Generative Media Engine.

Owned, privacy-first local AI image & video enhancement and generative media
engine across your configured compute fleet (`~/.config/barista/ai_fleet.json`):
  - Local workstation: Metal/FFmpeg/VideoToolbox CAS, NLMeans, VidStab,
    Optical Flow, Film Looks, Cinematic Motion Synthesis, and local Vision AI
  - Remote GPU nodes (configured externally in `~/.config/barista/ai_fleet.json`):
    CUDA FP16 Spandrel Super-Resolution, Diffusers Text-to-Image / Image-to-Image
    with optional Hi-Res Fix chaining, Neural Video Upscaling, and Neural I2V

Streams JSON-lines progress to stdout for native SwiftUI consumption in
Barista View.app and Barista Files.app. Remote staging files are always cleaned
up in `try/finally` blocks to protect user media privacy.
"""

from __future__ import annotations

import argparse
import base64
import json
import math
import os
import platform
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any


HOME_STR = str(Path.home())
STUDIO_DIR = Path.home() / "Pictures" / "Barista AI Studio"
LIBRARY_INDEX = Path.home() / ".local" / "state" / "barista" / "ai_studio.json"
FLEET_CACHE = Path.home() / ".local" / "state" / "barista" / "ai_fleet_cache.json"


def fleet_config_path() -> Path:
    override = os.environ.get("BARISTA_AI_FLEET_CONFIG")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".config" / "barista" / "ai_fleet.json"


def load_fleet_config() -> dict[str, Any]:
    path = fleet_config_path()
    default_cfg: dict[str, Any] = {
        "local": {
            "label": "Local Workstation",
            "short_label": "Local",
            "vlm_endpoint": "http://127.0.0.1:1234/v1",
            "vlm_label": "Local Vision Server",
        },
        "remote_nodes": [],
    }
    if not path.exists():
        return default_cfg
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(raw, dict):
            local = dict(default_cfg["local"])
            if isinstance(raw.get("local"), dict):
                local.update(raw["local"])
            remotes = raw.get("remote_nodes")
            if not isinstance(remotes, list):
                remotes = []
            return {"local": local, "remote_nodes": [r for r in remotes if isinstance(r, dict) and r.get("id") and r.get("ssh")]}
    except Exception:
        pass
    return default_cfg


def load_node_specs() -> dict[str, dict[str, Any]]:
    cfg = load_fleet_config()
    specs: dict[str, dict[str, Any]] = {}
    for entry in cfg["remote_nodes"]:
        nid = str(entry["id"])
        specs[nid] = {
            "id": nid,
            "ssh": str(entry["ssh"]),
            "label": str(entry.get("label") or nid),
            "short_label": str(entry.get("short_label") or entry.get("label") or nid),
            "os": str(entry.get("os") or "windows").lower(),
            "python_candidates": [str(p) for p in entry.get("python_candidates", [])],
            "model_dirs": [str(d) for d in entry.get("model_dirs", [])],
            "gen_image_dirs": [str(d) for d in entry.get("gen_image_dirs", [])],
            "gen_video_dirs": [str(d) for d in entry.get("gen_video_dirs", [])],
            "stage_dir": str(entry.get("stage_dir") or r"C:\tmp\barista-enhance"),
        }
    return specs


FLEET_CFG = load_fleet_config()
NODE_SPECS = load_node_specs()


def redact(text: str) -> str:
    if not text:
        return ""
    return text.replace(HOME_STR, "~")


def emit(event: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(event, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def emit_progress(progress: float, stage: str, detail: str = "") -> None:
    emit({
        "type": "progress",
        "progress": max(0.0, min(1.0, float(progress))),
        "stage": stage,
        "detail": redact(detail),
    })


def find_bin(name: str, env_var: str | None = None) -> str | None:
    if env_var:
        override = os.environ.get(env_var)
        if override and os.path.isfile(override) and os.access(override, os.X_OK):
            return override
    for candidate in (f"/opt/homebrew/bin/{name}", f"/usr/local/bin/{name}", f"/usr/bin/{name}"):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return shutil.which(name)


FFMPEG = find_bin("ffmpeg", "BARISTA_FFMPEG_BIN")
FFPROBE = find_bin("ffprobe", "BARISTA_FFPROBE_BIN")

MODEL_CATALOG = {
    "realesrgan_x4plus": {
        "filename": "RealESRGAN_x4plus.pth",
        "url": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
        "title": "Real-ESRGAN x4+ (Photo)",
        "scale": 4,
    },
    "realesrgan_anime": {
        "filename": "RealESRGAN_x4plus_anime_6B.pth",
        "url": "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth",
        "title": "Real-ESRGAN x4+ Anime / Art",
        "scale": 4,
    },
    "ultrasharp_4x": {
        "filename": "4x-UltraSharp.pth",
        "url": "https://huggingface.co/Kim2091/UltraSharp/resolve/main/4x-UltraSharp.pth",
        "title": "4x-UltraSharp (High Detail)",
        "scale": 4,
    },
}

GEN_MODEL_CATALOG = {
    "sdxl_base": {
        "repo": "stabilityai/stable-diffusion-xl-base-1.0",
        "folder_name": "sdxl-base-1.0",
        "kind": "image",
        "title": "SDXL Base 1.0 (Undistilled · Best LoRA & Anatomy Fidelity)",
        "ignore_patterns": [
            "*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*",
            "sd_xl_base_*", "*model.safetensors", "*diffusion_pytorch_model.safetensors",
        ],
    },
    "sdxl_turbo": {
        "repo": "stabilityai/sdxl-turbo",
        "folder_name": "sdxl-turbo",
        "kind": "image",
        "title": "SDXL-Turbo (Fast 4-step Txt2Img / Img2Img)",
        "ignore_patterns": [
            "*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*",
            "sd_xl_turbo_*", "*model.safetensors", "*diffusion_pytorch_model.safetensors",
        ],
    },
    "ltx_video": {
        "repo": "Lightricks/LTX-Video-0.9.5",
        "folder_name": "LTX-Video",
        "kind": "video",
        "title": "LTX-Video 0.9.5 (Fast Neural I2V / V2V / FLF)",
        "ignore_patterns": [
            "*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*",
            "media/*", "*.mp4", "ltx-video-*.safetensors", "ltxv-*.safetensors",
        ],
    },
    "wan22_ti2v_5b": {
        "repo": "Wan-AI/Wan2.2-TI2V-5B-Diffusers",
        "folder_name": "Wan2.2-TI2V-5B",
        "kind": "video",
        "title": "Wan 2.2 5B (720p Cinema I2V / V2V)",
        "ignore_patterns": ["*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*", "assets/*", "examples/*", "*.mp4"],
    },
    "wan21_i2v_14b": {
        "repo": "Wan-AI/Wan2.1-I2V-14B-480P-Diffusers",
        "folder_name": "Wan2.1-I2V-14B",
        "kind": "video",
        "title": "Wan 2.1 14B (Flagship Cinema I2V)",
        "ignore_patterns": ["*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*"],
    },
    "wan21_flf2v_14b": {
        "repo": "Wan-AI/Wan2.1-FLF2V-14B-720P-Diffusers",
        "folder_name": "Wan2.1-FLF2V-14B",
        "kind": "video",
        "title": "Wan 2.1 14B (720p First+Last Frame)",
        "ignore_patterns": ["*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*"],
    },
}

LOOK_FILTERS = {
    "none": [],
    "filmic_35mm": [
        "eq=contrast=1.08:saturation=1.04:gamma=0.98",
        "colorbalance=rs=0.04:gs=0.01:bs=-0.04:rh=0.03:bh=-0.02",
    ],
    "cyber_noir": [
        "eq=contrast=1.18:saturation=1.22:brightness=-0.03",
        "colorbalance=rs=-0.06:gs=0.02:bs=0.10:rm=0.04:bm=0.06",
    ],
    "golden_hour": [
        "eq=contrast=1.05:saturation=1.14:gamma=1.03",
        "colorbalance=rs=0.08:gs=0.03:bs=-0.08:rh=0.06:gh=0.02:bh=-0.05",
    ],
    "anime_vivid": [
        "eq=contrast=1.10:saturation=1.28:gamma=1.01",
        "vibrance=intensity=0.35",
    ],
    "crisp_editorial": [
        "eq=contrast=1.12:saturation=0.96:gamma=0.99",
        "cas=strength=0.35",
    ],
    "bw_silver": [
        "hue=s=0",
        "eq=contrast=1.22:brightness=-0.02:gamma=0.96",
    ],
}

ASPECT_DIMS = {
    "1:1": (1024, 1024),
    "16:9": (1344, 768),
    "9:16": (768, 1344),
    "4:3": (1152, 896),
    "3:4": (896, 1152),
    "3:2": (1216, 832),
    "2:3": (832, 1216),
}


def run_powershell(ssh_host: str, script: str, timeout: int = 20, retries: int = 2) -> tuple[int, str, str]:
    encoded = base64.b64encode(script.encode("utf-16le")).decode("ascii")
    use_stdin = len(encoded) > 5500
    cmd = [
        "ssh",
        "-o", "ConnectTimeout=8",
        "-o", "ServerAliveInterval=15",
        "-o", "BatchMode=yes",
        "-o", "LogLevel=ERROR",
        ssh_host,
        "powershell", "-NoProfile", "-NonInteractive",
    ]
    if use_stdin:
        cmd += ["-Command", "-"]
        stdin_text = script + "\n"
    else:
        cmd += ["-EncodedCommand", encoded]
        stdin_text = None
    last_rc, last_out, last_err = 1, "", ""
    for attempt in range(max(1, retries)):
        try:
            proc = subprocess.run(
                cmd,
                input=stdin_text,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
            )
            last_rc, last_out, last_err = proc.returncode, proc.stdout, proc.stderr
            transient = last_rc == 255 or any(
                tok in last_err.lower() for tok in ("connection reset", "broken pipe", "closed by remote")
            )
            if not transient or attempt + 1 >= retries:
                return last_rc, last_out, last_err
            time.sleep(0.8 * (attempt + 1))
        except subprocess.TimeoutExpired:
            last_rc, last_out, last_err = 124, "", "SSH timed out"
            if attempt + 1 >= retries:
                return last_rc, last_out, last_err
        except OSError as exc:
            return 1, "", redact(str(exc))
    return last_rc, last_out, last_err


def scp_transfer(src: str, dst: str, timeout: int = 90, retries: int = 2) -> tuple[int, str]:
    cmd = [
        "scp", "-q",
        "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=8",
        "-o", "LogLevel=ERROR",
        src, dst,
    ]
    last_err = ""
    for attempt in range(max(1, retries)):
        try:
            proc = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
            )
            if proc.returncode == 0:
                return 0, ""
            last_err = proc.stderr.strip()
            if attempt + 1 < retries:
                time.sleep(0.8 * (attempt + 1))
        except subprocess.TimeoutExpired:
            last_err = "SCP timed out"
        except OSError as exc:
            return 1, redact(str(exc))
    return 1, redact(last_err)


_SWEPT_STAGE_DIRS: set[str] = set()


def sweep_stale_remote_staging(ssh_host: str, stage_dir: str, max_age_hours: int = 24) -> None:
    """Privacy hygiene watchdog: purges orphaned remote staging files older than
    `max_age_hours` (e.g., if Mac slept mid-job) at most once per run per host.
    """
    key = f"{ssh_host}|{stage_dir}"
    if key in _SWEPT_STAGE_DIRS:
        return
    _SWEPT_STAGE_DIRS.add(key)
    run_powershell(
        ssh_host,
        (
            f"if (Test-Path '{stage_dir}') {{ "
            f"Get-ChildItem -Path '{stage_dir}' -ErrorAction SilentlyContinue | "
            f"Where-Object {{ $_.LastWriteTime -lt (Get-Date).AddHours(-{int(max_age_hours)}) }} | "
            f"Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }}"
        ),
        timeout=12,
        retries=1,
    )


def cleanup_remote(ssh_host: str, paths: list[str]) -> None:
    if not paths:
        return
    quoted = ",".join(f"'{p}'" for p in paths)
    run_powershell(
        ssh_host,
        f"Remove-Item -Recurse -Force {quoted} -ErrorAction SilentlyContinue",
        timeout=12,
        retries=1,
    )
    first = paths[0]
    if "\\" in first:
        parent = first.rsplit("\\", 1)[0]
        if parent:
            sweep_stale_remote_staging(ssh_host, parent)


def record_library_entry(entry: dict[str, Any]) -> None:
    try:
        LIBRARY_INDEX.parent.mkdir(parents=True, exist_ok=True)
        existing: list[dict[str, Any]] = []
        if LIBRARY_INDEX.exists():
            try:
                raw = json.loads(LIBRARY_INDEX.read_text(encoding="utf-8"))
                if isinstance(raw, list):
                    existing = raw
            except Exception:
                existing = []
        existing.insert(0, entry)
        trimmed = existing[:500]
        tmp = LIBRARY_INDEX.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(trimmed, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        tmp.replace(LIBRARY_INDEX)
    except Exception:
        pass


def save_fleet_cache(nodes: list[dict[str, Any]]) -> None:
    try:
        FLEET_CACHE.parent.mkdir(parents=True, exist_ok=True)
        payload = {"updated_at": time.time(), "nodes": nodes}
        tmp = FLEET_CACHE.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        tmp.replace(FLEET_CACHE)
    except Exception:
        pass


def media_dimensions(path: Path) -> tuple[int, int]:
    try:
        from PIL import Image
        with Image.open(path) as im:
            return int(im.size[0]), int(im.size[1])
    except Exception:
        pass
    if FFPROBE:
        try:
            out = subprocess.check_output(
                [FFPROBE, "-v", "error", "-select_streams", "v:0",
                 "-show_entries", "stream=width,height", "-of", "csv=s=x:p=0", str(path)],
                text=True, timeout=8,
            ).strip()
            if "x" in out:
                w, h = out.split("x", 1)
                return int(w), int(h)
        except Exception:
            pass
    return 0, 0


def probe_remote_node(node_id: str) -> dict[str, Any]:
    spec = NODE_SPECS[node_id]
    py_list = ",".join(f'"{p}"' for p in spec["python_candidates"])
    dir_list = ",".join(f'"{d}"' for d in spec["model_dirs"])
    gen_img_list = ",".join(f'"{d}"' for d in spec.get("gen_image_dirs", []))
    gen_vid_list = ",".join(f'"{d}"' for d in spec.get("gen_video_dirs", []))
    ps = rf"""
$ErrorActionPreference = 'SilentlyContinue'
$res = @{{
  id = '{node_id}'
  label = '{spec["label"]}'
  short_label = '{spec["short_label"]}'
  reachable = $true
  gpu = ''
  vram_total_mb = 0
  vram_free_mb = 0
  python = ''
  python_spandrel = ''
  python_diffusers = ''
  cuda = $false
  spandrel = $false
  diffusers = $false
  ffmpeg = ''
  models = @()
  gen_image_models = @()
  gen_video_models = @()
  vlm_models = @()
}}
$smi = & nvidia-smi --query-gpu=name,memory.total,memory.free --format=csv,noheader,nounits 2>$null
if ($smi) {{
  $parts = ($smi | Select-Object -First 1) -split ','
  if ($parts.Count -ge 3) {{
    $res.gpu = $parts[0].Trim()
    $res.vram_total_mb = [int]($parts[1].Trim())
    $res.vram_free_mb = [int]($parts[2].Trim())
  }}
}}
$ff = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
if ($ff) {{ $res.ffmpeg = $ff }}
foreach ($p in @({py_list})) {{
  if (Test-Path $p) {{
    $chk = & $p -c "import json, importlib.util; print(json.dumps(dict(torch=bool(importlib.util.find_spec('torch')), spandrel=bool(importlib.util.find_spec('spandrel')), diffusers=bool(importlib.util.find_spec('diffusers')))))" 2>$null
    if ($chk) {{
      $obj = $chk | ConvertFrom-Json
      if ($obj.torch) {{
        if (-not $res.python) {{ $res.python = $p }}
        $res.cuda = ($res.gpu -ne '')
        if ($obj.spandrel -and -not $res.python_spandrel) {{
          $res.python_spandrel = $p
          $res.spandrel = $true
          $res.python = $p
        }}
        if ($obj.diffusers -and -not $res.python_diffusers) {{
          $res.python_diffusers = $p
          $res.diffusers = $true
        }}
      }}
    }}
  }}
}}
$found = New-Object System.Collections.Generic.List[string]
foreach ($d in @({dir_list})) {{
  if (Test-Path $d) {{
    Get-ChildItem -Path $d -File | Where-Object {{ $_.Extension -in '.pth','.pt','.safetensors','.ckpt','.onnx' }} | ForEach-Object {{
      if (-not $found.Contains($_.Name)) {{ $found.Add($_.Name) }}
    }}
  }}
}}
$res.models = @($found)

$gimg = New-Object System.Collections.Generic.List[string]
$gvid = New-Object System.Collections.Generic.List[string]
foreach ($d in @({gen_img_list})) {{
  if (Test-Path $d) {{
    Get-ChildItem -Path $d -Recurse -Depth 3 -Filter 'model_index.json' -File | ForEach-Object {{
      $dir = $_.Directory.FullName
      $low = $dir.ToLower()
      if ($low -match 'ltx|svd|video|wan|cogvideo|animatediff|hunyuan') {{
        if (-not $gvid.Contains($dir)) {{ $gvid.Add($dir) }}
      }} else {{
        if (-not $gimg.Contains($dir)) {{ $gimg.Add($dir) }}
      }}
    }}
  }}
}}
foreach ($d in @({gen_vid_list})) {{
  if (Test-Path $d) {{
    Get-ChildItem -Path $d -Recurse -Depth 3 -Filter 'model_index.json' -File | ForEach-Object {{
      $dir = $_.Directory.FullName
      if ($dir.ToLower() -match 'ltx|svd|video|wan|cogvideo|animatediff|hunyuan') {{
        if (-not $gvid.Contains($dir)) {{ $gvid.Add($dir) }}
      }}
    }}
  }}
}}
$res.gen_image_models = @($gimg)
$res.gen_video_models = @($gvid)

$lm = (Invoke-RestMethod http://127.0.0.1:1234/v1/models -TimeoutSec 2 -ErrorAction SilentlyContinue).data
if ($lm) {{
  $res.vlm_models = @($lm | ForEach-Object {{ $_.id }} | Where-Object {{ $_ -match 'vl|vision|llava|pixtral|qwen.*vl|gemma.*3|internvl|minicpm' }})
}}
$res | ConvertTo-Json -Compress -Depth 4
"""
    rc, out, err = run_powershell(spec["ssh"], ps, timeout=28, retries=2)
    if rc != 0:
        return {
            "id": node_id,
            "label": spec["label"],
            "short_label": spec["short_label"],
            "reachable": False,
            "error": redact(err.strip() or f"exit {rc}"),
            "gpu": "",
            "vram_total_mb": 0,
            "vram_free_mb": 0,
            "cuda": False,
            "spandrel": False,
            "diffusers": False,
            "models": [],
            "gen_image_models": [],
            "gen_video_models": [],
            "vlm_models": [],
        }
    for line in reversed(out.splitlines()):
        line = line.strip()
        if line.startswith("{") and line.endswith("}"):
            try:
                parsed = json.loads(line)
                for key in ("models", "gen_image_models", "gen_video_models", "vlm_models"):
                    val = parsed.get(key)
                    if isinstance(val, str):
                        parsed[key] = [val]
                    elif val is None:
                        parsed[key] = []
                parsed.setdefault("short_label", spec["short_label"])
                return parsed
            except json.JSONDecodeError:
                pass
    return {
        "id": node_id,
        "label": spec["label"],
        "short_label": spec["short_label"],
        "reachable": False,
        "error": "Unparseable probe output",
        "models": [],
        "gen_image_models": [],
        "gen_video_models": [],
        "vlm_models": [],
    }


def probe_local_node() -> dict[str, Any]:
    local_cfg = FLEET_CFG["local"]
    chip = platform.processor() or platform.machine()
    try:
        brand = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
        if brand:
            chip = brand
    except Exception:
        pass
    mem_mb = 0
    try:
        mem_bytes = int(subprocess.check_output(["sysctl", "-n", "hw.memsize"], text=True).strip())
        mem_mb = mem_bytes // (1024 * 1024)
    except Exception:
        pass

    vlm_models: list[str] = []
    vlm_endpoint = str(local_cfg.get("vlm_endpoint") or "http://127.0.0.1:1234/v1").rstrip("/")
    try:
        with urllib.request.urlopen(f"{vlm_endpoint}/models", timeout=1.5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            for item in data.get("data", []):
                mid = str(item.get("id", ""))
                low = mid.lower()
                if any(tok in low for tok in ("vl", "vision", "llava", "pixtral", "internvl", "minicpm", "gemma-3")):
                    vlm_models.append(mid)
    except Exception:
        pass

    base_label = str(local_cfg.get("label") or "Local")
    short_label = str(local_cfg.get("short_label") or "Local")
    return {
        "id": "local",
        "label": f"{base_label} ({chip})",
        "short_label": short_label,
        "reachable": True,
        "gpu": f"{chip} Metal + VideoToolbox",
        "vram_total_mb": mem_mb,
        "vram_free_mb": mem_mb,
        "cuda": False,
        "spandrel": False,
        "diffusers": False,
        "ffmpeg": FFMPEG or "",
        "models": ["lanczos_cas_metal", "pixel_art_crisp", "nlmeans_denoise", "optical_flow_fps"],
        "gen_image_models": ["local_relight_style"],
        "gen_video_models": ["local_cinematic_motion"],
        "vlm_models": vlm_models,
    }


def cmd_probe_nodes() -> int:
    local_info = probe_local_node()
    remote_ids = list(NODE_SPECS.keys())
    remotes: list[dict[str, Any]] = []
    if remote_ids:
        with ThreadPoolExecutor(max_workers=max(1, min(4, len(remote_ids)))) as pool:
            futs = [pool.submit(probe_remote_node, nid) for nid in remote_ids]
            remotes = [f.result() for f in futs]
    nodes = [local_info] + remotes
    save_fleet_cache(nodes)
    emit({"type": "nodes", "nodes": nodes})
    return 0


def cmd_list_library() -> int:
    items: list[dict[str, Any]] = []
    if LIBRARY_INDEX.exists():
        try:
            raw = json.loads(LIBRARY_INDEX.read_text(encoding="utf-8"))
            if isinstance(raw, list):
                items = [e for e in raw if isinstance(e, dict) and Path(str(e.get("output_path", ""))).exists()]
        except Exception:
            items = []
    emit({"type": "library", "items": items})
    return 0


VIDEO_EXTS = {
    ".mov", ".mp4", ".m4v", ".mkv", ".webm", ".avi", ".flv", ".wmv", ".asf", ".ogv",
    ".mpg", ".mpeg", ".m2ts", ".mts", ".ts", ".vob", ".mxf", ".3gp", ".3g2",
}


def extract_frame_if_video(source: Path, timestamp: float, tmpdir: Path) -> tuple[Path, bool]:
    if source.suffix.lower() not in VIDEO_EXTS:
        return source, False
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required to extract video frames.")
    frame = tmpdir / "frame.png"
    cmd = [FFMPEG, "-y", "-v", "error"]
    if timestamp > 0.05:
        cmd += ["-ss", f"{timestamp:.3f}"]
    cmd += ["-i", str(source), "-frames:v", "1", str(frame)]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not frame.exists():
        raise RuntimeError(f"Could not extract frame: {redact(proc.stderr.strip())}")
    return frame, True


def query_local_vlm(image_path: Path, instruction: str | None = None) -> tuple[str | None, str | None]:
    local_cfg = FLEET_CFG["local"]
    vlm_endpoint = str(local_cfg.get("vlm_endpoint") or "http://127.0.0.1:1234/v1").rstrip("/")
    vlm_label = str(local_cfg.get("vlm_label") or "Local Vision Server")
    from PIL import Image
    img = Image.open(image_path).convert("RGB")
    img.thumbnail((640, 640))
    buf_path = image_path.parent / "vlm_probe.jpg"
    img.save(buf_path, format="JPEG", quality=82)
    b64 = base64.b64encode(buf_path.read_bytes()).decode("ascii")

    prompt_text = instruction or (
        "Briefly inspect this image for photo/video restoration and creative remixing. "
        "Reply in 2 short sentences: (1) subject & visual quality issues "
        "(blur, noise, compression, anime/pixel art, low-res), and "
        "(2) a concise texture/scene prompt."
    )

    try:
        with urllib.request.urlopen(f"{vlm_endpoint}/models", timeout=1.5) as resp:
            models = json.loads(resp.read().decode("utf-8")).get("data", [])
        vlm_id = None
        for m in models:
            mid = str(m.get("id", ""))
            low = mid.lower()
            if any(tok in low for tok in ("vl", "vision", "llava", "pixtral", "internvl", "minicpm", "gemma-3")):
                vlm_id = mid
                break
        if not vlm_id:
            return None, None
        payload = {
            "model": vlm_id,
            "max_tokens": 160,
            "temperature": 0.25,
            "messages": [{
                "role": "user",
                "content": [
                    {"type": "text", "text": prompt_text},
                    {"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64}"}},
                ],
            }],
        }
        req = urllib.request.Request(
            f"{vlm_endpoint}/chat/completions",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=12) as resp:
            body = json.loads(resp.read().decode("utf-8"))
            content = body["choices"][0]["message"]["content"].strip()
            return content, f"{vlm_label} ({vlm_id})"
    except Exception:
        return None, None


def cmd_analyze(args: argparse.Namespace) -> int:
    source = Path(args.input).expanduser().resolve()
    if not source.exists():
        emit({"type": "error", "message": f"File not found: {redact(str(source))}"})
        return 1

    with tempfile.TemporaryDirectory(prefix="barista-analyze-") as td:
        tmpdir = Path(td)
        frame_path, is_video = extract_frame_if_video(source, args.timestamp, tmpdir)
        from PIL import Image, ImageFilter, ImageStat

        img = Image.open(frame_path)
        w, h = img.size
        rgb = img.convert("RGB")
        gray = rgb.convert("L")

        sample = gray.copy()
        sample.thumbnail((640, 640))
        sw, sh = sample.size
        px = sample.tobytes()

        lap_vals: list[float] = []
        for y in range(1, sh - 1, 2):
            row = y * sw
            up = (y - 1) * sw
            dn = (y + 1) * sw
            for x in range(1, sw - 1, 2):
                c = px[row + x]
                lap = (px[up + x] + px[dn + x] + px[row + x - 1] + px[row + x + 1]) - 4 * c
                lap_vals.append(float(lap))
        sharpness = statistics.pvariance(lap_vals) if lap_vals else 0.0

        med = sample.filter(ImageFilter.MedianFilter(size=3))
        mpx = med.tobytes()
        diffs = [abs(a - b) for a, b in zip(px[::3], mpx[::3])]
        noise_level = statistics.mean(diffs) if diffs else 0.0

        edge_8 = []
        edge_inner = []
        for y in range(2, sh - 2, 4):
            row = y * sw
            for x in range(2, sw - 2):
                d = abs(px[row + x] - px[row + x - 1])
                if x % 8 == 0:
                    edge_8.append(d)
                else:
                    edge_inner.append(d)
        blockiness = (statistics.mean(edge_8) / max(statistics.mean(edge_inner), 0.5)) if edge_8 else 1.0

        stat = ImageStat.Stat(gray)
        contrast = stat.stddev[0]
        small_colors = len(rgb.resize((min(w, 128), min(h, 128))).getcolors(maxcolors=512) or [])
        is_pixel_art = (not is_video) and max(w, h) <= 1024 and 0 < small_colors <= 96

        denoise = 0.0
        sharpen = 0.35
        deartifact = 0.0
        scale = 2
        preset = "photo_clarity"
        notes: list[str] = []

        if is_pixel_art:
            preset = "pixel_art"
            scale = 4 if max(w, h) <= 320 else 2
            denoise = 0.0
            sharpen = 0.0
            notes.append(f"Crisp limited-palette sprite/pixel art ({w}×{h}, {small_colors} colors)")
        elif is_video:
            preset = "video_restore"
            scale = 2 if max(w, h) < 1920 else 1
            denoise = min(0.85, (noise_level - 2.0) / 8.0) if noise_level > 4.2 else 0.25
            if noise_level > 4.2:
                notes.append("Visible video grain/noise")
            if sharpness < 180:
                sharpen = 0.55
                notes.append("Soft video detail")
            if blockiness > 1.18:
                deartifact = 0.65
                notes.append("Compression macroblocking detected")
            if max(w, h) < 1280:
                notes.append(f"Low-res video ({w}×{h}) benefits from 2× super-resolution")
        else:
            if max(w, h) <= 900:
                preset = "ultra_4x"
                scale = 4
                notes.append(f"Low resolution ({w}×{h}) — 4× neural upscale recommended")
            elif max(w, h) <= 1920:
                preset = "photo_clarity"
                scale = 2
                notes.append(f"Standard resolution ({w}×{h}) — 2× clarity upscale recommended")
            else:
                preset = "low_light_denoise" if noise_level > 4.5 else "photo_clarity"
                scale = 1
                notes.append(f"High resolution ({w}×{h}) — 1× restoration pass recommended")

            if noise_level > 4.5:
                denoise = min(0.85, (noise_level - 2.0) / 8.5)
                notes.append(f"Elevated noise floor ({noise_level:.1f})")
            elif noise_level > 2.5:
                denoise = 0.25

            if sharpness < 160:
                sharpen = 0.60
                notes.append("Soft focus — adaptive deblur/sharpen boosted")
            elif sharpness > 900:
                sharpen = 0.15
                notes.append("Already sharp — gentle micro-contrast only")

            if blockiness > 1.18:
                deartifact = min(0.85, (blockiness - 1.0) * 2.2)
                notes.append("JPEG compression artifacts detected")

            if contrast < 36:
                notes.append("Flat dynamic range — subtle tone boost recommended")

        vlm_note, vlm_source = query_local_vlm(frame_path)
        diagnosis = " · ".join(notes) if notes else f"Clean {w}×{h} media"
        if vlm_note:
            diagnosis = f"{diagnosis}\nVision AI ({vlm_source}): {vlm_note}"

        emit({
            "type": "analysis",
            "width": w,
            "height": h,
            "is_video": is_video,
            "sharpness": round(sharpness, 1),
            "noise": round(noise_level, 2),
            "blockiness": round(blockiness, 3),
            "contrast": round(contrast, 1),
            "preset": preset,
            "scale": scale,
            "denoise": round(denoise, 2),
            "sharpen": round(sharpen, 2),
            "deartifact": round(deartifact, 2),
            "diagnosis": diagnosis,
            "vlm_prompt": vlm_note or "",
            "vlm_source": vlm_source or "",
        })
    return 0


def build_local_vf(cfg: dict[str, Any], is_video: bool) -> list[str]:
    filters: list[str] = []
    scale = int(cfg.get("scale", 2))
    preset = str(cfg.get("preset", "photo_clarity"))
    denoise = float(cfg.get("denoise", 0.25))
    sharpen = float(cfg.get("sharpen", 0.35))
    deartifact = float(cfg.get("deartifact", 0.0))
    grain = float(cfg.get("grain", 0.0))
    tone = bool(cfg.get("tone_boost", False))
    exposure = max(-1.0, min(1.0, float(cfg.get("exposure", 0.0))))
    vibrance = max(-1.0, min(1.0, float(cfg.get("vibrance", 0.0))))
    shadows = max(-1.0, min(1.0, float(cfg.get("shadows", 0.0))))
    highlights = max(-1.0, min(1.0, float(cfg.get("highlights", 0.0))))
    look = str(cfg.get("look", "none"))
    deinterlace = bool(cfg.get("deinterlace", False))
    fps_mode = str(cfg.get("fps_mode", "original"))
    speed = float(cfg.get("speed", 1.0))

    if is_video and deinterlace:
        filters.append("bwdif=mode=send_frame:parity=auto:deint=all")

    if deartifact > 0.05:
        strength = max(0.05, min(0.85, deartifact))
        filters.append(f"deblock=filter=strong:block=8:alpha={0.08 + strength * 0.12:.3f}:beta={0.04 + strength * 0.06:.3f}")
        filters.append(f"gradfun=strength={1.2 + strength * 3.0:.2f}:radius=12")

    if denoise > 0.05:
        if is_video:
            luma = 1.5 + denoise * 6.0
            chroma = 1.2 + denoise * 4.5
            temp = 2.5 + denoise * 6.5
            filters.append(f"hqdn3d={luma:.2f}:{chroma:.2f}:{temp:.2f}:{temp * 0.85:.2f}")
        else:
            s = 1.0 + denoise * 6.0
            filters.append(f"nlmeans=s={s:.2f}:p=5:r=9")

    if scale > 1:
        if preset == "pixel_art":
            filters.append(f"scale=iw*{scale}:ih*{scale}:flags=neighbor")
        else:
            filters.append(f"scale=iw*{scale}:ih*{scale}:flags=lanczos+accurate_rnd+full_chroma_int")

    if sharpen > 0.03 and preset != "pixel_art":
        cas_strength = max(0.05, min(0.95, sharpen * 0.85))
        filters.append(f"cas=strength={cas_strength:.3f}")
        if sharpen > 0.45:
            amt = (sharpen - 0.35) * 0.9
            filters.append(f"unsharp=5:5:{amt:.2f}:3:3:0.0")

    contrast = 1.06 if tone else 1.0
    sat = (1.07 if tone else 1.0) + vibrance * 0.45
    brightness = exposure * 0.14
    gamma = (1.02 if tone else 1.0) + shadows * 0.25 - highlights * 0.12
    gamma = max(0.55, min(1.8, gamma))
    if tone or abs(exposure) > 0.01 or abs(vibrance) > 0.01 or abs(shadows) > 0.01 or abs(highlights) > 0.01:
        filters.append(f"eq=contrast={contrast:.3f}:saturation={max(0.0, sat):.3f}:brightness={brightness:.3f}:gamma={gamma:.3f}")

    if abs(vibrance) > 0.05:
        filters.append(f"vibrance=intensity={vibrance * 0.55:.3f}")

    if look in LOOK_FILTERS and LOOK_FILTERS[look]:
        filters.extend(LOOK_FILTERS[look])

    if grain > 0.02:
        alls = int(round(grain * 12))
        if alls > 0:
            filters.append(f"noise=alls={alls}:allf=t+u")

    if is_video and abs(speed - 1.0) > 0.02:
        clamped_speed = max(0.25, min(4.0, speed))
        filters.append(f"setpts={1.0 / clamped_speed:.4f}*PTS")
        if clamped_speed < 0.95 and fps_mode == "original":
            filters.append("minterpolate=fps=60:mi_mode=mci:mc_mode=aobmc:me_mode=bidir:vsbmc=1")

    if is_video and fps_mode != "original":
        target_fps = {"60": 60, "120": 120}.get(fps_mode)
        if target_fps:
            filters.append(f"minterpolate=fps={target_fps}:mi_mode=mci:mc_mode=aobmc:me_mode=bidir:vsbmc=1")

    return filters


def blend_with_original(source: Path, enhanced: Path, output: Path, blend: float) -> None:
    alpha = max(0.0, min(1.0, float(blend)))
    if alpha >= 0.995:
        if enhanced != output:
            shutil.copy2(enhanced, output)
        return
    from PIL import Image
    enh = Image.open(enhanced).convert("RGB")
    src = Image.open(source).convert("RGB")
    if src.size != enh.size:
        src = src.resize(enh.size, Image.Resampling.LANCZOS)
    mixed = Image.blend(src, enh, alpha)
    save_image_format(mixed, output)


def save_image_format(image: Any, output: Path) -> None:
    ext = output.suffix.lower()
    if ext in (".jpg", ".jpeg"):
        image.convert("RGB").save(output, format="JPEG", quality=94, subsampling=0)
    elif ext == ".webp":
        image.save(output, format="WEBP", quality=92, method=4)
    elif ext in (".tif", ".tiff"):
        image.save(output, format="TIFF")
    else:
        image.save(output, format="PNG", compress_level=2)


def enhance_image_local(source: Path, output: Path, cfg: dict[str, Any]) -> None:
    if not FFMPEG:
        raise RuntimeError("ffmpeg not found on local workstation.")
    emit_progress(0.2, "Local Pipeline", "Running Metal/FFmpeg high-precision filter graph…")
    filters = build_local_vf(cfg, is_video=False)
    blend = float(cfg.get("blend", 1.0))
    with tempfile.TemporaryDirectory(prefix="barista-local-enh-") as td:
        stage_out = Path(td) / ("stage" + (output.suffix.lower() or ".png"))
        target = stage_out if blend < 0.995 else output
        cmd = [FFMPEG, "-y", "-v", "error", "-i", str(source)]
        if filters:
            cmd += ["-vf", ",".join(filters)]
        if target.suffix.lower() in (".jpg", ".jpeg"):
            cmd += ["-q:v", "2"]
        cmd.append(str(target))
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode != 0:
            raise RuntimeError(f"Local FFmpeg enhance failed: {redact(proc.stderr.strip())}")
        if blend < 0.995:
            emit_progress(0.88, "Blending Detail", f"Mixing {int(blend * 100)}% enhanced with original…")
            blend_with_original(source, stage_out, output, blend)
    emit_progress(0.95, "Finalizing", "Saved locally enhanced image")


def pick_spandrel_model(models: list[str], requested_model: str, preset: str) -> str:
    if requested_model in MODEL_CATALOG:
        cand = MODEL_CATALOG[requested_model]["filename"]
        if cand in models:
            return cand
    elif requested_model in models:
        return requested_model
    preferred = (
        ["RealESRGAN_x4plus_anime_6B.pth", "4x-UltraSharp.pth", "RealESRGAN_x4plus.pth"]
        if preset == "anime"
        else ["4x-UltraSharp.pth", "RealESRGAN_x4plus.pth", "RealESRGAN_x4plus_anime_6B.pth"]
    )
    for p in preferred:
        if p in models:
            return p
    return models[0]


def enhance_image_remote_gpu(node_id: str, source: Path, output: Path, cfg: dict[str, Any]) -> str:
    """Runs tiled FP16 CUDA neural super-resolution on a configured remote GPU node."""
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    if not probe.get("reachable"):
        raise RuntimeError(f"{spec['label']} is unreachable: {probe.get('error', '')}")
    py_exe = probe.get("python_spandrel") or probe.get("python")
    if not probe.get("cuda") or not py_exe:
        raise RuntimeError(f"{spec['label']} has no CUDA Python environment detected.")
    if not probe.get("spandrel") or not probe.get("models"):
        raise RuntimeError(
            f"{spec['label']} needs Spandrel & upscale weights installed. Click 'Setup SR' in AI Studio."
        )

    models = probe["models"]
    chosen_filename = pick_spandrel_model(models, str(cfg.get("model", "auto")), str(cfg.get("preset", "photo_clarity")))
    tile_size = max(256, min(1024, int(cfg.get("tile_size", 512))))

    job_id = f"job_{int(time.time() * 1000)}_{os.getpid()}"
    stage_dir = spec["stage_dir"]
    remote_in = f"{stage_dir}\\{job_id}_in{source.suffix.lower() or '.png'}"
    remote_out = f"{stage_dir}\\{job_id}_out.png"
    remote_script = f"{stage_dir}\\{job_id}_run.py"
    remote_files = [remote_in, remote_out, remote_script]

    try:
        emit_progress(0.12, f"Transferring to {spec['label']}", f"Uploading {source.name}…")
        run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{stage_dir}' | Out-Null", timeout=12)

        rc_up, err_up = scp_transfer(str(source), f"{spec['ssh']}:{remote_in.replace(chr(92), '/')}", timeout=60)
        if rc_up != 0:
            raise RuntimeError(f"SCP upload failed: {err_up}")

        model_dirs_py = repr(spec["model_dirs"])
        target_scale = int(cfg.get("scale", 2))
        worker_py = f"""
import os, sys, math, torch
import numpy as np
from PIL import Image
from spandrel import ModelLoader

model_name = {chosen_filename!r}
model_path = None
for d in {model_dirs_py}:
    cand = os.path.join(d, model_name)
    if os.path.isfile(cand):
        model_path = cand
        break
if not model_path:
    raise FileNotFoundError(f"Model {{model_name}} not found")

device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
desc = ModelLoader(device=device).load_from_file(model_path)
model = desc.model.eval().to(device)
use_fp16 = device.type == "cuda"
if use_fp16:
    try:
        model = model.half()
    except Exception:
        use_fp16 = False

img = Image.open({remote_in!r}).convert("RGB")
arr = np.asarray(img, dtype=np.float32) / 255.0
tensor = torch.from_numpy(arr).permute(2, 0, 1).unsqueeze(0)
_, _, h, w = tensor.shape
m_scale = getattr(desc, "scale", 4) or 4
tile = {tile_size}
overlap = 32

out = torch.zeros((1, 3, h * m_scale, w * m_scale), dtype=torch.float32)
weight = torch.zeros((1, 1, h * m_scale, w * m_scale), dtype=torch.float32)

with torch.inference_mode():
    ys = list(range(0, h, max(tile - overlap, 64))) or [0]
    xs = list(range(0, w, max(tile - overlap, 64))) or [0]
    for y0 in ys:
        y1 = min(y0 + tile, h)
        y0 = max(0, y1 - tile)
        for x0 in xs:
            x1 = min(x0 + tile, w)
            x0 = max(0, x1 - tile)
            patch = tensor[:, :, y0:y1, x0:x1].to(device)
            if use_fp16:
                patch = patch.half()
            pred = model(patch).float().cpu().clamp(0, 1)
            oy0, oy1 = y0 * m_scale, y1 * m_scale
            ox0, ox1 = x0 * m_scale, x1 * m_scale
            out[:, :, oy0:oy1, ox0:ox1] += pred
            weight[:, :, oy0:oy1, ox0:ox1] += 1.0

merged = (out / weight.clamp(min=1.0)).squeeze(0).permute(1, 2, 0).numpy()
result = Image.fromarray(np.clip(merged * 255.0 + 0.5, 0, 255).astype(np.uint8))

req_scale = {target_scale}
if req_scale > 0 and req_scale != m_scale:
    result = result.resize((int(round(w * req_scale)), int(round(h * req_scale))), Image.Resampling.LANCZOS)

result.save({remote_out!r}, format="PNG", compress_level=2)
print("BARISTA_GPU_OK", result.size[0], result.size[1], model_name)
"""
        emit_progress(0.35, f"Neural Super-Res on {spec['label']}", f"Running FP16 {chosen_filename} ({tile_size}px tiles)…")
        with tempfile.TemporaryDirectory(prefix="barista-gpu-script-") as sdir:
            local_script = Path(sdir) / "run.py"
            local_script.write_text(worker_py, encoding="utf-8")
            rc_sc, err_sc = scp_transfer(str(local_script), f"{spec['ssh']}:{remote_script.replace(chr(92), '/')}", timeout=30)
            if rc_sc != 0:
                raise RuntimeError(f"SCP script upload failed: {err_sc}")

        rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' '{remote_script}'", timeout=300, retries=1)
        if rc != 0 or "BARISTA_GPU_OK" not in out:
            raise RuntimeError(f"GPU neural inference failed on {spec['label']}: {summarize_remote_error(err, out)}")

        emit_progress(0.80, f"Downloading from {spec['label']}", "Pulling GPU output back locally…")
        with tempfile.TemporaryDirectory(prefix="barista-gpu-dl-") as dl:
            raw_out = Path(dl) / "gpu_out.png"
            rc_dl, err_dl = scp_transfer(f"{spec['ssh']}:{remote_out.replace(chr(92), '/')}", str(raw_out), timeout=120)
            if rc_dl != 0 or not raw_out.exists():
                raise RuntimeError(f"SCP download failed: {err_dl}")

            finish_cfg = dict(cfg)
            finish_cfg["scale"] = 1
            finish_cfg["denoise"] = min(float(cfg.get("denoise", 0.0)), 0.15)
            finish_cfg["deartifact"] = 0.0
            post_filters = build_local_vf(finish_cfg, is_video=False)
            staged = Path(dl) / "finished.png"
            if post_filters and FFMPEG:
                emit_progress(0.88, "Finishing Pass", "Applying micro-contrast & color finish…")
                cmd = [FFMPEG, "-y", "-v", "error", "-i", str(raw_out), "-vf", ",".join(post_filters), str(staged)]
                proc = subprocess.run(cmd, capture_output=True, text=True)
                if proc.returncode != 0 or not staged.exists():
                    staged = raw_out
            else:
                staged = raw_out

            blend = float(cfg.get("blend", 1.0))
            if blend < 0.995:
                emit_progress(0.94, "Blending Detail", f"Mixing {int(blend * 100)}% neural output with original…")
                blend_with_original(source, staged, output, blend)
            else:
                from PIL import Image
                if output.suffix.lower() == ".png":
                    shutil.copy2(staged, output)
                else:
                    save_image_format(Image.open(staged), output)
    finally:
        cleanup_remote(spec["ssh"], remote_files)

    return f"{spec['label']} · {chosen_filename}"


def resolve_compute_node(requested: str, cfg: dict[str, Any], require_diffusers: bool = False) -> str:
    if requested == "local" or requested in NODE_SPECS:
        return requested
    preset = str(cfg.get("preset", "photo_clarity"))
    scale = int(cfg.get("scale", 2))
    if not require_diffusers and preset == "pixel_art":
        return "local"
    if require_diffusers or scale >= 2 or float(cfg.get("generative_strength", 0.0)) > 0:
        for cand in NODE_SPECS.keys():
            p = probe_remote_node(cand)
            if not p.get("reachable") or not p.get("cuda"):
                continue
            if require_diffusers and p.get("diffusers") and (p.get("gen_image_models") or p.get("gen_video_models")):
                return cand
            if not require_diffusers and p.get("spandrel") and p.get("models"):
                return cand
    return "local"


def crop_spot_patch(source_img: Path, spot: dict[str, Any], out_patch: Path) -> tuple[int, int, int, int]:
    """Extracts the normalized spot rectangle `(x, y, w, h)` from `source_img`."""
    from PIL import Image
    with Image.open(source_img) as im:
        iw, ih = im.size
        x = max(0.0, min(0.98, float(spot.get("x", 0.0))))
        y = max(0.0, min(0.98, float(spot.get("y", 0.0))))
        w = max(0.02, min(1.0 - x, float(spot.get("w", 1.0))))
        h = max(0.02, min(1.0 - y, float(spot.get("h", 1.0))))
        px = int(round(x * iw))
        py = int(round(y * ih))
        pw = max(16, min(iw - px, int(round(w * iw))))
        ph = max(16, min(ih - py, int(round(h * ih))))
        patch = im.convert("RGB").crop((px, py, px + pw, py + ph))
        patch.save(out_patch, format="PNG")
        return px, py, pw, ph


def composite_spot_patch(original_img: Path, edited_patch: Path, box: tuple[int, int, int, int],
                         feather: float, output: Path) -> None:
    """Seamlessly composites `edited_patch` back into `original_img` at `box` with soft feathered edges."""
    from PIL import Image, ImageDraw, ImageFilter
    px, py, pw, ph = box
    with Image.open(original_img) as orig_im, Image.open(edited_patch) as patch_im:
        base = orig_im.convert("RGBA")
        patch = patch_im.convert("RGBA").resize((pw, ph), Image.Resampling.LANCZOS)
        f = max(0.0, min(0.35, float(feather)))
        radius = max(1, int(round(min(pw, ph) * f * 0.45)))
        mask = Image.new("L", (pw, ph), 0)
        draw = ImageDraw.Draw(mask)
        inset = min(radius, pw // 4, ph // 4)
        draw.rectangle([inset, inset, max(inset, pw - inset - 1), max(inset, ph - inset - 1)], fill=255)
        if radius > 1:
            mask = mask.filter(ImageFilter.GaussianBlur(radius=radius))
        layer = Image.new("RGBA", base.size, (0, 0, 0, 0))
        layer.paste(patch, (px, py))
        full_mask = Image.new("L", base.size, 0)
        full_mask.paste(mask, (px, py))
        merged = Image.composite(layer, base, full_mask)
        ext = output.suffix.lower()
        if ext in (".jpg", ".jpeg"):
            merged.convert("RGB").save(output, format="JPEG", quality=94, subsampling=0)
        elif ext == ".webp":
            merged.save(output, format="WEBP", quality=92)
        else:
            merged.convert("RGB").save(output, format="PNG")


def apply_spot_video_correction(source: Path, output: Path, spot: dict[str, Any], cfg: dict[str, Any]) -> str:
    """Applies localized enhancement/correction to a rectangular region `(x, y, w, h)`
    during an optional `[start, end]` timeframe of `source`, feathering edges cleanly."""
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required for video spot correction.")
    from PIL import Image, ImageDraw, ImageFilter

    meta = probe_video_meta(source)
    vw = max(64, int(meta.get("width") or 1280))
    vh = max(64, int(meta.get("height") or 720))
    vdur = max(0.2, float(meta.get("duration") or 4.0))

    x = max(0.0, min(0.96, float(spot.get("x", 0.0))))
    y = max(0.0, min(0.96, float(spot.get("y", 0.0))))
    w = max(0.04, min(1.0 - x, float(spot.get("w", 1.0))))
    h = max(0.04, min(1.0 - y, float(spot.get("h", 1.0))))
    px = (int(round(x * vw)) // 2) * 2
    py = (int(round(y * vh)) // 2) * 2
    pw = max(32, ((min(vw - px, int(round(w * vw)))) // 2) * 2)
    ph = max(32, ((min(vh - py, int(round(h * vh)))) // 2) * 2)

    start_sec = max(0.0, float(spot.get("start", 0.0)))
    end_sec = float(spot.get("end", vdur))
    if end_sec <= start_sec or end_sec > vdur + 0.05:
        end_sec = vdur
    seg_dur = max(0.15, end_sec - start_sec)
    feather = max(0.0, min(0.35, float(spot.get("feather", 0.14))))
    codec = str(cfg.get("codec", "hevc"))

    with tempfile.TemporaryDirectory(prefix="barista-spotvid-") as td:
        tmpdir = Path(td)
        crop_clip = tmpdir / "spot_crop.mp4"
        edited_clip = tmpdir / "spot_edited.mp4"

        emit_progress(0.18, "Extracting Spot Region", f"{pw}×{ph} @ ({px},{py}) [{start_sec:.1f}s–{end_sec:.1f}s]…")
        subprocess.run(
            [FFMPEG, "-y", "-v", "error", "-ss", f"{start_sec:.3f}", "-t", f"{seg_dur:.3f}",
             "-i", str(source), "-vf", f"crop={pw}:{ph}:{px}:{py}", "-an",
             "-c:v", "hevc_videotoolbox", "-q:v", "76", "-tag:v", "hvc1", "-pix_fmt", "yuv420p", str(crop_clip)],
            capture_output=True, text=True, check=True,
        )

        # Build localized filter / GPU pass on ONLY the cropped timeframe clip
        spot_prompt = str(spot.get("prompt", "")).strip() or str(cfg.get("prompt", "")).strip()
        requested_node = str(cfg.get("node", "auto"))
        used_engine = "Local Spot Correction"
        did_gpu = False
        if spot_prompt and requested_node != "local" and str(cfg.get("mode", "")) in ("neural_v2v", "auto"):
            cand_nodes = [requested_node] if requested_node in NODE_SPECS else list(NODE_SPECS.keys())
            for cand in cand_nodes:
                p = probe_remote_node(cand)
                if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                    try:
                        v_cfg = dict(cfg)
                        v_cfg["prompt"] = spot_prompt
                        v_cfg["preserve_audio"] = False
                        used_engine, _ = generate_video_neural_v2v(cand, crop_clip, edited_clip, v_cfg)
                        did_gpu = True
                        break
                    except Exception:
                        pass

        if not did_gpu:
            # Local targeted enhancement / restoration / look pass on the spot patch
            patch_cfg = dict(cfg)
            patch_cfg["scale"] = 1
            patch_cfg["node"] = "local"
            patch_cfg["record_library"] = False
            patch_args = argparse.Namespace(input=str(crop_clip), output=str(edited_clip), config=json.dumps(patch_cfg))
            if cmd_enhance_video(patch_args) != 0 or not edited_clip.exists():
                shutil.copy2(crop_clip, edited_clip)
            used_engine = f"Localized Video Spot ({pw}×{ph}, {start_sec:.1f}–{end_sec:.1f}s)"

        # Build feathered alpha mask PNG matching (pw, ph) for invisible edges
        mask_path = tmpdir / "spot_mask.png"
        radius = max(1, int(round(min(pw, ph) * feather * 0.45)))
        mask = Image.new("L", (pw, ph), 0)
        draw = ImageDraw.Draw(mask)
        inset = min(radius, pw // 4, ph // 4)
        draw.rectangle([inset, inset, max(inset, pw - inset - 1), max(inset, ph - inset - 1)], fill=255)
        if radius > 1:
            mask = mask.filter(ImageFilter.GaussianBlur(radius=radius))
        mask.save(mask_path, format="PNG")

        emit_progress(0.84, "Compositing Spot Patch", f"Blending region into {start_sec:.1f}s–{end_sec:.1f}s…")
        vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"] if codec == "h264" else [
            "-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"
        ]
        fc = (
            f"[1:v]scale={pw}:{ph},setpts=PTS+{start_sec:.3f}/TB,format=rgba[p_rgb];"
            f"[2:v]scale={pw}:{ph},format=gray[p_a];"
            f"[p_rgb][p_a]alphamerge[patch];"
            f"[0:v][patch]overlay=x={px}:y={py}:enable='between(t,{start_sec:.3f},{end_sec:.3f})':eof_action=pass,format=yuv420p[v]"
        )
        proc = subprocess.run(
            [FFMPEG, "-y", "-v", "error",
             "-i", str(source), "-i", str(edited_clip), "-loop", "1", "-i", str(mask_path),
             "-filter_complex", fc, "-map", "[v]", "-map", "0:a?", "-c:a", "copy"] + vcodec + ["-movflags", "+faststart", str(output)],
            capture_output=True, text=True,
        )
        if proc.returncode != 0 or not output.exists():
            raise RuntimeError(f"Spot video composite failed: {redact(proc.stderr.strip()[:300])}")
        return used_engine


def cmd_enhance_image(args: argparse.Namespace) -> int:
    t0 = time.monotonic()
    source = Path(args.input).expanduser().resolve()
    output = Path(args.output).expanduser().resolve()
    cfg = json.loads(args.config) if args.config else {}
    output.parent.mkdir(parents=True, exist_ok=True)
    spot = cfg.get("spot_region") if isinstance(cfg.get("spot_region"), dict) else None
    has_spot = bool(spot and float(spot.get("w", 0)) >= 0.02 and float(spot.get("h", 0)) >= 0.02)

    with tempfile.TemporaryDirectory(prefix="barista-img-") as td:
        tmpdir = Path(td)
        work_src, _ = extract_frame_if_video(source, float(cfg.get("preview_time", 0.0)), tmpdir)
        run_src = work_src
        run_out = output
        spot_box: tuple[int, int, int, int] | None = None
        if has_spot and spot is not None:
            run_src = tmpdir / "spot_in.png"
            run_out = tmpdir / "spot_out.png"
            spot_box = crop_spot_patch(work_src, spot, run_src)
            emit_progress(0.15, "Enhancing Spot Region", f"{spot_box[2]}×{spot_box[3]} px patch…")

        requested_node = str(cfg.get("node", "auto"))
        node = resolve_compute_node(requested_node, cfg)
        engine = f"{FLEET_CFG['local'].get('short_label', 'Local')} Metal/FFmpeg"
        fallback_note = ""

        if node in NODE_SPECS:
            try:
                engine = enhance_image_remote_gpu(node, run_src, run_out, cfg)
            except Exception as exc:
                if requested_node == "auto":
                    fallback_note = f" (fallback from {node}: {redact(str(exc))})"
                    node = "local"
                    enhance_image_local(run_src, run_out, cfg)
                else:
                    emit({"type": "error", "message": redact(str(exc))})
                    return 1
        else:
            enhance_image_local(run_src, run_out, cfg)

        if has_spot and spot is not None and spot_box is not None and run_out.exists():
            composite_spot_patch(work_src, run_out, spot_box, float(spot.get("feather", 0.14)), output)
            engine = f"Spot Region · {engine}"

    elapsed = int((time.monotonic() - t0) * 1000)
    if bool(cfg.get("record_library", False)):
        w, h = media_dimensions(output)
        record_library_entry({
            "id": str(uuid.uuid4()),
            "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "kind": "enhance_image",
            "output_path": str(output),
            "source_path": str(source),
            "engine": engine + fallback_note,
            "node": node,
            "preset": str(cfg.get("preset", "")),
            "scale": int(cfg.get("scale", 2)),
            "prompt": "",
            "seed": 0,
            "width": w,
            "height": h,
            "elapsed_ms": elapsed,
        })

    emit_progress(1.0, "Complete", engine)
    emit({
        "type": "result",
        "ok": True,
        "output": str(output),
        "node": node,
        "engine": engine + fallback_note,
        "elapsed_ms": elapsed,
    })
    return 0


def probe_video_meta(url: Path) -> dict[str, Any]:
    meta = {"duration": 0.0, "fps": 30.0, "width": 0, "height": 0}
    if not FFPROBE:
        return meta
    try:
        raw = subprocess.check_output(
            [FFPROBE, "-v", "error", "-print_format", "json", "-show_format", "-show_streams", str(url)],
            text=True, timeout=10,
        )
        data = json.loads(raw)
        dur = float(data.get("format", {}).get("duration", 0) or 0)
        if math.isfinite(dur) and dur > 0:
            meta["duration"] = dur
        for st in data.get("streams", []):
            if st.get("codec_type") == "video":
                meta["width"] = int(st.get("width", 0) or 0)
                meta["height"] = int(st.get("height", 0) or 0)
                rate = st.get("avg_frame_rate") or st.get("r_frame_rate") or "30/1"
                if "/" in rate:
                    num, den = rate.split("/", 1)
                    if float(den) > 0:
                        fps = float(num) / float(den)
                        if 1 <= fps <= 240:
                            meta["fps"] = fps
                break
    except Exception:
        pass
    return meta


def enhance_video_remote_gpu(node_id: str, source: Path, output: Path, cfg: dict[str, Any]) -> str:
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    py_exe = probe.get("python_spandrel") or probe.get("python")
    if not probe.get("reachable") or not probe.get("cuda") or not py_exe or not probe.get("spandrel") or not probe.get("models"):
        raise RuntimeError(f"{spec['label']} neural GPU upscaler is not ready.")
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required for GPU video assembly.")

    meta = probe_video_meta(source)
    chosen_filename = pick_spandrel_model(probe["models"], str(cfg.get("model", "auto")), str(cfg.get("preset", "video_restore")))
    target_scale = max(1, int(cfg.get("scale", 2)))
    tile_size = max(256, min(1024, int(cfg.get("tile_size", 512))))
    codec = str(cfg.get("codec", "hevc"))

    job_id = f"vid_{int(time.time() * 1000)}_{os.getpid()}"
    stage_dir = spec["stage_dir"]
    remote_job_dir = f"{stage_dir}\\{job_id}"
    remote_tar_in = f"{stage_dir}\\{job_id}_in.tar"
    remote_tar_out = f"{stage_dir}\\{job_id}_out.tar"
    remote_script = f"{stage_dir}\\{job_id}_run.py"
    remote_cleanup = [remote_job_dir, remote_tar_in, remote_tar_out, remote_script]

    try:
        with tempfile.TemporaryDirectory(prefix="barista-gpu-vid-") as td:
            tmpdir = Path(td)
            in_dir = tmpdir / "in_frames"
            out_dir = tmpdir / "out_frames"
            in_dir.mkdir()
            out_dir.mkdir()

            emit_progress(0.08, "Extracting Frames", "Decoding source video frames locally…")
            p_ext = subprocess.run(
                [FFMPEG, "-y", "-v", "error", "-i", str(source), "-qscale:v", "2", str(in_dir / "f_%06d.jpg")],
                capture_output=True, text=True,
            )
            frames = sorted(in_dir.glob("f_*.jpg"))
            if p_ext.returncode != 0 or not frames:
                raise RuntimeError(f"Frame extraction failed: {redact(p_ext.stderr.strip())}")
            if len(frames) > 900:
                raise RuntimeError(
                    f"Clip has {len(frames)} frames (>900 frame batch limit for SSH neural video). Trim first or use local VideoToolbox."
                )

            tar_in = tmpdir / "in.tar"
            subprocess.run(
                ["tar", "--exclude=._*", "--exclude=.DS_Store", "-cf", str(tar_in), "-C", str(in_dir), "."],
                env={**os.environ, "COPYFILE_DISABLE": "1"},
                check=True,
            )

            emit_progress(0.18, f"Uploading {len(frames)} Frames", f"Sending frames to {spec['label']}…")
            run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{remote_job_dir}' | Out-Null", timeout=12)
            rc_up, err_up = scp_transfer(str(tar_in), f"{spec['ssh']}:{remote_tar_in.replace(chr(92), '/')}", timeout=180)
            if rc_up != 0:
                raise RuntimeError(f"Frame archive upload failed: {err_up}")

            worker_py = f"""
import os, tarfile, glob, torch
import numpy as np
from PIL import Image
from spandrel import ModelLoader

job_dir = {remote_job_dir!r}
in_dir = os.path.join(job_dir, "in")
out_dir = os.path.join(job_dir, "out")
os.makedirs(in_dir, exist_ok=True)
os.makedirs(out_dir, exist_ok=True)
with tarfile.open({remote_tar_in!r}, "r") as tf:
    tf.extractall(in_dir)

model_name = {chosen_filename!r}
model_path = None
for d in {spec["model_dirs"]!r}:
    cand = os.path.join(d, model_name)
    if os.path.isfile(cand):
        model_path = cand
        break
if not model_path:
    raise FileNotFoundError(model_name)

device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
desc = ModelLoader(device=device).load_from_file(model_path)
model = desc.model.eval().to(device)
use_fp16 = device.type == "cuda"
if use_fp16:
    try:
        model = model.half()
    except Exception:
        use_fp16 = False

m_scale = getattr(desc, "scale", 4) or 4
req_scale = {target_scale}
tile = {tile_size}
overlap = 32
files = sorted(glob.glob(os.path.join(in_dir, "f_*.jpg")))
total = len(files)

with torch.inference_mode():
    for fp in files:
        img = Image.open(fp).convert("RGB")
        arr = np.asarray(img, dtype=np.float32) / 255.0
        tensor = torch.from_numpy(arr).permute(2, 0, 1).unsqueeze(0)
        _, _, h, w = tensor.shape
        out = torch.zeros((1, 3, h * m_scale, w * m_scale), dtype=torch.float32)
        weight = torch.zeros((1, 1, h * m_scale, w * m_scale), dtype=torch.float32)
        ys = list(range(0, h, max(tile - overlap, 64))) or [0]
        xs = list(range(0, w, max(tile - overlap, 64))) or [0]
        for y0 in ys:
            y1 = min(y0 + tile, h)
            y0 = max(0, y1 - tile)
            for x0 in xs:
                x1 = min(x0 + tile, w)
                x0 = max(0, x1 - tile)
                patch = tensor[:, :, y0:y1, x0:x1].to(device)
                if use_fp16:
                    patch = patch.half()
                pred = model(patch).float().cpu().clamp(0, 1)
                oy0, oy1 = y0 * m_scale, y1 * m_scale
                ox0, ox1 = x0 * m_scale, x1 * m_scale
                out[:, :, oy0:oy1, ox0:ox1] += pred
                weight[:, :, oy0:oy1, ox0:ox1] += 1.0
        merged = (out / weight.clamp(min=1.0)).squeeze(0).permute(1, 2, 0).numpy()
        result = Image.fromarray(np.clip(merged * 255.0 + 0.5, 0, 255).astype(np.uint8))
        if req_scale > 0 and req_scale != m_scale:
            rw = max(2, (int(round(w * req_scale)) // 2) * 2)
            rh = max(2, (int(round(h * req_scale)) // 2) * 2)
            result = result.resize((rw, rh), Image.Resampling.LANCZOS)
        result.save(os.path.join(out_dir, os.path.basename(fp)), format="JPEG", quality=94)

with tarfile.open({remote_tar_out!r}, "w") as tf:
    for fn in sorted(os.listdir(out_dir)):
        tf.add(os.path.join(out_dir, fn), arcname=fn)
print("BARISTA_VID_GPU_OK", total)
"""
            local_script = tmpdir / "run_vid.py"
            local_script.write_text(worker_py, encoding="utf-8")
            rc_sc, err_sc = scp_transfer(str(local_script), f"{spec['ssh']}:{remote_script.replace(chr(92), '/')}", timeout=30)
            if rc_sc != 0:
                raise RuntimeError(f"Script upload failed: {err_sc}")

            emit_progress(0.32, f"Neural GPU Video ({len(frames)} frames)", f"Upscaling via {chosen_filename} on {spec['label']}…")
            rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' '{remote_script}'", timeout=900, retries=1)
            if rc != 0 or "BARISTA_VID_GPU_OK" not in out:
                raise RuntimeError(f"GPU video inference failed: {summarize_remote_error(err, out)}")

            emit_progress(0.78, "Downloading Upscaled Frames", f"Pulling enhanced batch from {spec['label']}…")
            tar_out = tmpdir / "out.tar"
            rc_dl, err_dl = scp_transfer(f"{spec['ssh']}:{remote_tar_out.replace(chr(92), '/')}", str(tar_out), timeout=240)
            if rc_dl != 0 or not tar_out.exists():
                raise RuntimeError(f"Download failed: {err_dl}")
            subprocess.run(["tar", "-xf", str(tar_out), "-C", str(out_dir)], check=True)

            emit_progress(0.88, "Encoding Video", f"Reassembling {meta['fps']:.2f}fps {codec.upper()} with original audio…")
            if codec == "prores":
                vcodec = ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"]
            elif codec == "h264":
                vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"]
            else:
                vcodec = ["-c:v", "hevc_videotoolbox", "-q:v", "70", "-tag:v", "hvc1", "-pix_fmt", "p010le"]

            cmd = [
                FFMPEG, "-y", "-v", "error",
                "-framerate", f"{meta['fps']:.6f}",
                "-i", str(out_dir / "f_%06d.jpg"),
                "-i", str(source),
                "-map", "0:v:0", "-map", "1:a:0?",
            ] + vcodec + ["-c:a", "copy", "-movflags", "+faststart", str(output)]
            p_enc = subprocess.run(cmd, capture_output=True, text=True)
            if p_enc.returncode != 0:
                raise RuntimeError(f"Video reassembly failed: {redact(p_enc.stderr.strip())}")
    finally:
        cleanup_remote(spec["ssh"], remote_cleanup)

    return f"{spec['label']} · {chosen_filename} ({codec.upper()})"


def cmd_enhance_video(args: argparse.Namespace) -> int:
    t0 = time.monotonic()
    source = Path(args.input).expanduser().resolve()
    output = Path(args.output).expanduser().resolve()
    cfg = json.loads(args.config) if args.config else {}
    output.parent.mkdir(parents=True, exist_ok=True)

    if not FFMPEG:
        emit({"type": "error", "message": "ffmpeg is required for video enhancement."})
        return 1

    requested_node = str(cfg.get("node", "local"))
    if requested_node in NODE_SPECS:
        try:
            engine = enhance_video_remote_gpu(requested_node, source, output, cfg)
            elapsed = int((time.monotonic() - t0) * 1000)
            if bool(cfg.get("record_library", True)):
                w, h = media_dimensions(output)
                record_library_entry({
                    "id": str(uuid.uuid4()),
                    "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "kind": "enhance_video",
                    "output_path": str(output),
                    "source_path": str(source),
                    "engine": engine,
                    "node": requested_node,
                    "preset": str(cfg.get("preset", "video_restore")),
                    "scale": int(cfg.get("scale", 2)),
                    "prompt": "",
                    "seed": 0,
                    "width": w,
                    "height": h,
                    "elapsed_ms": elapsed,
                })
            emit_progress(1.0, "Complete", engine)
            emit({"type": "result", "ok": True, "output": str(output), "node": requested_node, "engine": engine, "elapsed_ms": elapsed})
            return 0
        except Exception as exc:
            emit({"type": "error", "message": redact(str(exc))})
            return 1

    meta = probe_video_meta(source)
    duration = meta["duration"]
    stabilize = bool(cfg.get("stabilize", False))
    codec = str(cfg.get("codec", "hevc"))
    speed = float(cfg.get("speed", 1.0))
    filters = build_local_vf(cfg, is_video=True)

    spot = cfg.get("spot_region") if isinstance(cfg.get("spot_region"), dict) else None
    if spot and float(spot.get("w", 0)) >= 0.04 and float(spot.get("h", 0)) >= 0.04:
        try:
            engine = apply_spot_video_correction(source, output, spot, cfg)
            elapsed = int((time.monotonic() - t0) * 1000)
            if bool(cfg.get("record_library", False)):
                w, h = media_dimensions(output)
                record_library_entry({
                    "id": str(uuid.uuid4()),
                    "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "kind": "enhance_video",
                    "output_path": str(output),
                    "source_path": str(source),
                    "engine": engine,
                    "node": "local",
                    "preset": "spot_region",
                    "scale": 1,
                    "prompt": str(spot.get("prompt", "")).strip(),
                    "seed": 0,
                    "width": w,
                    "height": h,
                    "elapsed_ms": elapsed,
                })
            emit_progress(1.0, "Complete", engine)
            emit({"type": "result", "ok": True, "output": str(output), "node": "local", "engine": engine, "elapsed_ms": elapsed})
            return 0
        except Exception as exc:
            emit({"type": "error", "message": redact(str(exc))})
            return 1

    with tempfile.TemporaryDirectory(prefix="barista-vid-") as td:
        tmpdir = Path(td)
        if stabilize:
            emit_progress(0.08, "Stabilizing (Pass 1/2)", "Analyzing camera motion vectors…")
            trf = tmpdir / "transforms.trf"
            p1 = subprocess.run(
                [FFMPEG, "-y", "-v", "error", "-i", str(source),
                 "-vf", f"vidstabdetect=shakiness=6:accuracy=12:result={trf}", "-f", "null", "-"],
                capture_output=True, text=True,
            )
            if p1.returncode == 0 and trf.exists():
                filters.insert(0, f"vidstabtransform=input={trf}:smoothing=10:zoom=1.5:optzoom=1:interpol=bicubic")

        if codec == "prores":
            vcodec = ["-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le"]
        elif codec == "h264":
            vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"]
        else:
            vcodec = ["-c:v", "hevc_videotoolbox", "-q:v", "70", "-tag:v", "hvc1", "-pix_fmt", "p010le"]

        audio_args = ["-c:a", "copy"]
        if abs(speed - 1.0) > 0.02:
            clamped = max(0.5, min(2.0, speed))
            audio_args = ["-filter:a", f"atempo={clamped:.3f}", "-c:a", "aac", "-b:a", "192k"]

        cmd = [FFMPEG, "-y", "-v", "error", "-progress", "pipe:1", "-nostats", "-i", str(source)]
        if filters:
            cmd += ["-vf", ",".join(filters)]
        cmd += vcodec + audio_args + ["-movflags", "+faststart", str(output)]

        emit_progress(0.15 if stabilize else 0.05, "Rendering Video", f"Hardware encoding ({codec.upper()} VideoToolbox)…")
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert proc.stdout is not None
        eff_dur = duration / max(0.25, speed) if duration > 0 else 0
        for line in proc.stdout:
            line = line.strip()
            if line.startswith("out_time_us=") and eff_dur > 0:
                try:
                    us = int(line.split("=", 1)[1])
                    frac = min(0.98, max(0.05, (us / 1_000_000.0) / eff_dur))
                    emit_progress(frac, "Rendering Video", f"{int(frac * 100)}% · {codec.upper()} VideoToolbox")
                except ValueError:
                    pass
        _, stderr = proc.communicate()
        if proc.returncode != 0:
            emit({"type": "error", "message": f"Video enhance failed: {redact(stderr.strip()[:400])}"})
            return 1

    elapsed = int((time.monotonic() - t0) * 1000)
    engine = f"{FLEET_CFG['local'].get('short_label', 'Local')} VideoToolbox ({codec.upper()})"
    if bool(cfg.get("record_library", True)):
        w, h = media_dimensions(output)
        record_library_entry({
            "id": str(uuid.uuid4()),
            "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "kind": "enhance_video",
            "output_path": str(output),
            "source_path": str(source),
            "engine": engine,
            "node": "local",
            "preset": str(cfg.get("preset", "video_restore")),
            "scale": int(cfg.get("scale", 2)),
            "prompt": "",
            "seed": 0,
            "width": w,
            "height": h,
            "elapsed_ms": elapsed,
        })

    emit_progress(1.0, "Complete", engine)
    emit({"type": "result", "ok": True, "output": str(output), "node": "local", "engine": engine, "elapsed_ms": elapsed})
    return 0


def infer_lora_base_hint(lora_path: str, explicit_base: str = "") -> str:
    """Determines which base checkpoint a .safetensors LoRA was trained on:
    1) explicit `lora_base_model` from SubjectPack
    2) sidecar `<lora>.meta.json` written by train-lora
    3) fast header-only inspection of .safetensors tensor keys (SSD-1B vs SDXL vs Flux vs Wan).
    """
    if explicit_base:
        return os.path.basename(explicit_base.replace("\\", "/")).lower()
    if not lora_path:
        return ""
    lp = Path(lora_path).expanduser()
    meta_p = lp.with_suffix(lp.suffix + ".meta.json")
    if meta_p.is_file():
        try:
            meta = json.loads(meta_p.read_text(encoding="utf-8", errors="replace"))
            bm = str(meta.get("base_model_name") or meta.get("base_model") or "").strip()
            if bm:
                return os.path.basename(bm.replace("\\", "/")).lower()
        except Exception:
            pass
    if lp.is_file() and lp.suffix.lower() == ".safetensors":
        try:
            import struct
            with lp.open("rb") as fh:
                header_len = struct.unpack("<Q", fh.read(8))[0]
                if 2 <= header_len <= 16_000_000:
                    hdr = json.loads(fh.read(header_len).decode("utf-8", errors="replace"))
                    keys = [k for k in hdr.keys() if k != "__metadata__"]
                    if any("single_transformer_blocks" in k for k in keys):
                        return "flux"
                    if any(k.startswith("transformer.") and "blocks." in k for k in keys):
                        return "wan"
                    if any(k.startswith("unet.") for k in keys):
                        has_full_sdxl_blocks = any(
                            "mid_block.attentions.0.transformer_blocks.9" in k
                            or "down_blocks.2.attentions.0.transformer_blocks.9" in k
                            for k in keys
                        )
                        return "sdxl-base" if has_full_sdxl_blocks else "ssd-1b"
        except Exception:
            pass
    return ""


def pick_gen_model(gen_models: list[str], requested: str, lora_base_hint: str = "", has_lora: bool = False) -> str:
    req = requested.lower()
    if req != "auto":
        for m in gen_models:
            if req in m.lower():
                return m
    # If a Subject LoRA is attached, ALWAYS prefer the exact base checkpoint it was trained on!
    if lora_base_hint:
        hint = lora_base_hint.lower()
        for m in gen_models:
            if hint in m.lower() or os.path.basename(m.replace("\\", "/")).lower() == hint:
                return m
        if "sdxl" in hint and "turbo" not in hint:
            for m in gen_models:
                lm = m.lower()
                if "sdxl" in lm and "turbo" not in lm:
                    return m
    prefs = ("sdxl-base", "flux", "ssd-1b", "sdxl", "sdxl-turbo") if has_lora else ("sdxl-base", "sdxl-turbo", "ssd-1b", "sdxl", "flux")
    for pref in prefs:
        for m in gen_models:
            if pref in m.lower():
                return m
    return gen_models[0]


def run_face_detail_pass(node_id: str, img_path: Path, cfg: dict[str, Any]) -> bool:
    """Multi-pose high-res Face & Head Anatomy Refinement Pass (local ADetailer):
    detects frontal, 3/4, and left/right profile faces down to small full-body scales,
    refines the head/face at 768×768 with Subject LoRA at low denoise, and feathers seamlessly back."""
    if node_id not in NODE_SPECS or not img_path.exists():
        return False
    detail_box = cfg.get("detail_face_box") if isinstance(cfg.get("detail_face_box"), dict) else None
    is_small_full_body_face = False
    if detail_box is None:
        try:
            import cv2  # type: ignore
            im_cv = cv2.imread(str(img_path))
            if im_cv is not None:
                ih, iw = im_cv.shape[:2]
                gray = cv2.cvtColor(im_cv, cv2.COLOR_BGR2GRAY)
                gray = cv2.equalizeHist(gray)
                candidates: list[tuple[int, int, int, int]] = []
                for xml in ("haarcascade_frontalface_alt2.xml", "haarcascade_frontalface_default.xml"):
                    cas = cv2.CascadeClassifier(cv2.data.haarcascades + xml)
                    if not cas.empty():
                        det = cas.detectMultiScale(gray, scaleFactor=1.08, minNeighbors=4, minSize=(24, 24))
                        for r in det:
                            candidates.append((int(r[0]), int(r[1]), int(r[2]), int(r[3])))
                if not candidates:
                    # Catch side profiles & 3/4 turned heads (both left and right facing)
                    prof = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_profileface.xml")
                    if not prof.empty():
                        for r in prof.detectMultiScale(gray, scaleFactor=1.08, minNeighbors=4, minSize=(24, 24)):
                            candidates.append((int(r[0]), int(r[1]), int(r[2]), int(r[3])))
                        flipped = cv2.flip(gray, 1)
                        for r in prof.detectMultiScale(flipped, scaleFactor=1.08, minNeighbors=4, minSize=(24, 24)):
                            candidates.append((iw - int(r[0]) - int(r[2]), int(r[1]), int(r[2]), int(r[3])))
                if candidates:
                    fx, fy, fw, fh = max(candidates, key=lambda r: r[2] * r[3])
                    face_frac = (fw * fh) / float(max(1, iw * ih))
                    is_small_full_body_face = face_frac < 0.045
                    pad = 0.36 if is_small_full_body_face else 0.25
                    detail_box = {
                        "x": max(0.0, (fx - fw * pad) / iw),
                        "y": max(0.0, (fy - fh * pad) / ih),
                        "w": min(1.0, (fw * (1.0 + 2 * pad)) / iw),
                        "h": min(1.0, (fh * (1.0 + 2 * pad)) / ih),
                    }
        except Exception:
            detail_box = None
    if not detail_box or float(detail_box.get("w", 0)) < 0.03:
        return False
    try:
        with tempfile.TemporaryDirectory(prefix="barista-detail-") as dtd:
            d_in = Path(dtd) / "face_in.png"
            d_out = Path(dtd) / "face_out.png"
            d_box = crop_spot_region(img_path, detail_box, d_in, target_side=768)
            d_cfg = dict(cfg)
            d_cfg["strength"] = 0.34 if is_small_full_body_face else 0.28
            d_cfg["steps"] = max(22, min(32, int(cfg.get("steps", 26))))
            d_cfg["hires_scale"] = 1
            d_cfg["record_library"] = False
            d_cfg["identity_detail_pass"] = False
            d_cfg["prompt"] = f"sharp high-detail face portrait, clear eyes, natural skin texture, accurate facial anatomy, {cfg.get('prompt', '')}".strip(", ")
            generate_image_remote_gpu(node_id, d_in, d_out, d_cfg)
            if d_out.exists():
                composite_spot_patch(img_path, d_out, d_box, 0.16, img_path)
                return True
    except Exception:
        pass
    return False


def generate_image_remote_gpu(node_id: str, source: Path | None, output: Path, cfg: dict[str, Any]) -> tuple[str, int]:
    """Local Diffusers Text-to-Image or Image-to-Image on a configured remote GPU node,
    with optional Hi-Res Fix super-resolution chaining."""
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    if not probe.get("reachable"):
        raise RuntimeError(f"{spec['label']} is unreachable.")
    py_exe = probe.get("python_diffusers")
    gen_models = probe.get("gen_image_models", [])
    if not py_exe:
        raise RuntimeError(f"{spec['label']} needs diffusers installed. Click 'Setup Gen' in AI Studio.")
    if not gen_models:
        raise RuntimeError(f"No local diffusion checkpoints found on {spec['label']}. Click 'Setup Gen'.")

    lora_local_hint_src = str(cfg.get("lora_path", "")).strip()
    lora_base_hint = infer_lora_base_hint(lora_local_hint_src, str(cfg.get("lora_base_model", "")).strip())
    chosen_model = pick_gen_model(
        gen_models,
        str(cfg.get("model", "auto")),
        lora_base_hint=lora_base_hint,
        has_lora=bool(lora_local_hint_src),
    )
    prompt = str(cfg.get("prompt", "")).strip() or "high detail cinematic photography, crisp natural lighting, rich textures"
    negative = str(cfg.get("negative_prompt", "")).strip() or "blurry, low quality, artifacts, distorted, watermark"
    strength = max(0.12, min(0.95, float(cfg.get("strength", 0.55))))
    steps = max(4, min(50, int(cfg.get("steps", 22))))
    guidance = max(1.0, min(14.0, float(cfg.get("guidance", 7.0))))
    hires_scale = int(cfg.get("hires_scale", 1))
    aspect = str(cfg.get("aspect", "1:1"))
    tw, th = ASPECT_DIMS.get(aspect, (1024, 1024))
    seed = int(cfg.get("seed", -1))
    if seed < 0:
        seed = random.randint(1, 2_147_483_000)

    job_id = f"genimg_{int(time.time() * 1000)}_{os.getpid()}"
    stage_dir = spec["stage_dir"]
    remote_in = f"{stage_dir}\\{job_id}_in.png"
    remote_out = f"{stage_dir}\\{job_id}_out.png"
    remote_script = f"{stage_dir}\\{job_id}_run.py"
    remote_files = [remote_in, remote_out, remote_script]

    try:
        with tempfile.TemporaryDirectory(prefix="barista-genimg-") as td:
            tmpdir = Path(td)
            from PIL import Image
            run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{stage_dir}' | Out-Null", timeout=12)

            is_img2img = source is not None
            if source is not None:
                src_img = Image.open(source).convert("RGB")
                sw, sh = src_img.size
                max_side = int(cfg.get("max_side", 1024))
                scale = min(1.0, max_side / max(sw, sh)) if max(sw, sh) > max_side else max(1.0, 768 / max(sw, sh))
                tw = max(512, min(max_side, int(round(sw * scale / 64.0)) * 64))
                th = max(512, min(max_side, int(round(sh * scale / 64.0)) * 64))
                prep = tmpdir / "prep.png"
                src_img.resize((tw, th), Image.Resampling.LANCZOS).save(prep, format="PNG")
                emit_progress(0.14, f"Uploading Source to {spec['label']}", f"Prepared {tw}×{th} canvas…")
                rc_up, err_up = scp_transfer(str(prep), f"{spec['ssh']}:{remote_in.replace(chr(92), '/')}", timeout=60)
                if rc_up != 0:
                    raise RuntimeError(f"SCP upload failed: {err_up}")
            else:
                emit_progress(0.14, f"Preparing on {spec['label']}", f"Text-to-Image {tw}×{th} ({aspect})…")

            lora_local = str(cfg.get("video_lora_path") or cfg.get("lora_path") or "").strip()
            lora_weight = float(cfg.get("lora_weight", 0.85))
            remote_lora = ""
            if lora_local:
                lp = Path(lora_local).expanduser()
                if lp.is_file():
                    remote_lora = f"{stage_dir}\\{job_id}_lora{lp.suffix}"
                    remote_files.append(remote_lora)
                    emit_progress(0.18, f"Uploading Subject LoRA to {spec['label']}", lp.name)
                    rc_l, err_l = scp_transfer(str(lp), f"{spec['ssh']}:{remote_lora.replace(chr(92), '/')}", timeout=90)
                    if rc_l != 0:
                        raise RuntimeError(f"SCP LoRA upload failed: {err_l}")
                else:
                    # Remote path directly on GPU host
                    remote_lora = lora_local

            worker_py = f"""
import json, os, torch
from PIL import Image

model_dir = {chosen_model!r}
remote_lora = {remote_lora!r}
lora_weight = {lora_weight!r}
device = "cuda" if torch.cuda.is_available() else "cpu"
dtype = torch.float16 if device == "cuda" else torch.float32
is_img2img = {is_img2img!r}

cls_name = ""
idx_path = os.path.join(model_dir, "model_index.json")
if os.path.isfile(idx_path):
    try:
        cls_name = json.load(open(idx_path, "r", encoding="utf-8")).get("_class_name", "")
    except Exception:
        cls_name = ""

is_xl = "XL" in cls_name or "ssd-1b" in model_dir.lower() or "sdxl" in model_dir.lower()
if is_img2img:
    if is_xl:
        from diffusers import StableDiffusionXLImg2ImgPipeline as PipeCls
    elif "Flux" in cls_name or "flux" in model_dir.lower():
        from diffusers import FluxImg2ImgPipeline as PipeCls
    elif "StableDiffusion" in cls_name:
        from diffusers import StableDiffusionImg2ImgPipeline as PipeCls
    else:
        from diffusers import AutoPipelineForImage2Image as PipeCls
else:
    if is_xl:
        from diffusers import StableDiffusionXLPipeline as PipeCls
    elif "Flux" in cls_name or "flux" in model_dir.lower():
        from diffusers import FluxPipeline as PipeCls
    elif "StableDiffusion" in cls_name:
        from diffusers import StableDiffusionPipeline as PipeCls
    else:
        from diffusers import AutoPipelineForText2Image as PipeCls

has_fp16 = os.path.exists(os.path.join(model_dir, "unet", "diffusion_pytorch_model.fp16.safetensors"))
pipe = PipeCls.from_pretrained(
    model_dir,
    torch_dtype=dtype,
    variant="fp16" if has_fp16 else None,
    use_safetensors=True,
    local_files_only=True,
)
pipe = pipe.to(device)
if remote_lora and os.path.exists(remote_lora):
    try:
        pipe.load_lora_weights(remote_lora)
        if hasattr(pipe, "fuse_lora"):
            pipe.fuse_lora(lora_scale=float(lora_weight))
        print("BARISTA_LORA_OK", float(lora_weight))
    except Exception as _lora_exc:
        print("BARISTA_LORA_WARN", str(_lora_exc))
if hasattr(pipe, "enable_vae_slicing"):
    pipe.enable_vae_slicing()
if hasattr(pipe, "set_progress_bar_config"):
    pipe.set_progress_bar_config(disable=True)

gen = torch.Generator(device=device).manual_seed({seed})
steps = {steps}
strength = {strength}
kwargs = dict(
    prompt={prompt!r},
    negative_prompt={negative!r},
    num_inference_steps=steps,
    guidance_scale={guidance},
    generator=gen,
)
if is_img2img:
    init_img = Image.open({remote_in!r}).convert("RGB")
    if int(steps * strength) < 1:
        steps = max(4, int(1.0 / max(strength, 0.1)) + 1)
        kwargs["num_inference_steps"] = steps
    kwargs["image"] = init_img
    kwargs["strength"] = strength
else:
    kwargs["width"] = {tw}
    kwargs["height"] = {th}

if "turbo" in model_dir.lower():
    kwargs["guidance_scale"] = 0.0
    kwargs["num_inference_steps"] = max(4, min(steps, 6))

out = pipe(**kwargs).images[0]
out.save({remote_out!r}, format="PNG")
print("BARISTA_GENIMG_OK", out.size[0], out.size[1])
"""
            local_script = tmpdir / "run_genimg.py"
            local_script.write_text(worker_py, encoding="utf-8")
            rc_sc, err_sc = scp_transfer(str(local_script), f"{spec['ssh']}:{remote_script.replace(chr(92), '/')}", timeout=30)
            if rc_sc != 0:
                raise RuntimeError(f"SCP script upload failed: {err_sc}")

            model_label = Path(chosen_model.replace("\\", "/")).name
            emit_progress(0.32, f"Generating on {spec['label']}", f"Running {model_label} ({steps} steps)…")
            rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' -X utf8 '{remote_script}'", timeout=360, retries=1)
            if rc != 0 or "BARISTA_GENIMG_OK" not in out:
                raise RuntimeError(f"Image generation failed on {spec['label']}: {summarize_remote_error(err, out)}")

            lora_tag = ""
            for ln in out.splitlines():
                if ln.startswith("BARISTA_LORA_OK"):
                    lora_tag = f" + LoRA ({lora_weight:.2f})"
                elif ln.startswith("BARISTA_LORA_WARN"):
                    warn_msg = ln.replace("BARISTA_LORA_WARN", "", 1).strip()[:120]
                    lora_tag = " (LoRA mismatch!)"
                    emit_progress(0.72, "LoRA Mismatch Warning", f"Checkpoint {model_label} rejected LoRA: {warn_msg}")

            emit_progress(0.75, "Downloading Result", f"Pulling generated image from {spec['label']}…")
            raw_out = tmpdir / "out.png"
            rc_dl, err_dl = scp_transfer(f"{spec['ssh']}:{remote_out.replace(chr(92), '/')}", str(raw_out), timeout=90)
            if rc_dl != 0 or not raw_out.exists():
                raise RuntimeError(f"Download failed: {err_dl}")

            engine_label = f"{spec['label']} · {model_label}{lora_tag}"
            if hires_scale in (2, 4):
                emit_progress(0.82, f"Hi-Res Fix ({hires_scale}×)", f"Chaining neural super-resolution on {spec['label']}…")
                hires_cfg = {"scale": hires_scale, "model": "ultrasharp_4x", "preset": "photo_clarity", "tile_size": 512, "blend": 1.0}
                try:
                    sr_engine = enhance_image_remote_gpu(node_id, raw_out, output, hires_cfg)
                    return f"{engine_label} + Hi-Res {hires_scale}× ({sr_engine.split('·')[-1].strip()})", seed
                except Exception:
                    enhance_image_local(raw_out, output, hires_cfg)
                    return f"{engine_label} + Local Hi-Res {hires_scale}×", seed

            if output.suffix.lower() == ".png":
                shutil.copy2(raw_out, output)
            else:
                save_image_format(Image.open(raw_out), output)
            return engine_label, seed
    finally:
        cleanup_remote(spec["ssh"], remote_files)


def generate_image_local_fallback(source: Path, output: Path, cfg: dict[str, Any]) -> tuple[str, int]:
    from PIL import Image, ImageEnhance, ImageFilter
    emit_progress(0.35, "Local Style Synthesis", "Generating stylized variation locally…")
    prompt = str(cfg.get("prompt", "")).lower()
    strength = max(0.1, min(1.0, float(cfg.get("strength", 0.55))))
    seed = int(cfg.get("seed", -1))
    if seed < 0:
        seed = random.randint(1, 999999)
    img = Image.open(source).convert("RGB")
    out = img.copy()
    if any(k in prompt for k in ("noir", "monochrome", "black and white", "b&w")):
        out = ImageEnhance.Color(out).enhance(max(0.0, 1.0 - strength))
        out = ImageEnhance.Contrast(out).enhance(1.0 + strength * 0.35)
    elif any(k in prompt for k in ("cyber", "neon", "vibrant", "anime", "vivid")):
        out = ImageEnhance.Color(out).enhance(1.0 + strength * 0.65)
        out = ImageEnhance.Contrast(out).enhance(1.0 + strength * 0.25)
        out = ImageEnhance.Sharpness(out).enhance(1.0 + strength * 0.8)
    elif any(k in prompt for k in ("dream", "soft", "glow", "ethereal", "pastel")):
        glow = out.filter(ImageFilter.GaussianBlur(radius=4 + strength * 6))
        out = Image.blend(out, glow, strength * 0.45)
        out = ImageEnhance.Brightness(out).enhance(1.0 + strength * 0.12)
    else:
        out = ImageEnhance.Contrast(out).enhance(1.0 + strength * 0.2)
        out = ImageEnhance.Color(out).enhance(1.0 + strength * 0.25)
        out = ImageEnhance.Sharpness(out).enhance(1.0 + strength * 0.5)
    save_image_format(out, output)
    return f"{FLEET_CFG['local'].get('short_label', 'Local')} Style Engine", seed


def cmd_generate_image(args: argparse.Namespace) -> int:
    t0 = time.monotonic()
    source = Path(args.input).expanduser().resolve() if args.input else None
    output = Path(args.output).expanduser().resolve()
    cfg = json.loads(args.config) if args.config else {}
    output.parent.mkdir(parents=True, exist_ok=True)
    spot = cfg.get("spot_region") if isinstance(cfg.get("spot_region"), dict) else None
    has_spot = bool(source is not None and spot and float(spot.get("w", 0)) >= 0.02 and float(spot.get("h", 0)) >= 0.02)

    with tempfile.TemporaryDirectory(prefix="barista-gimg-") as td:
        tmpdir = Path(td)
        work_src: Path | None = None
        if source is not None:
            work_src, _ = extract_frame_if_video(source, float(cfg.get("preview_time", 0.0)), tmpdir)
        run_src = work_src
        run_out = output
        run_cfg = dict(cfg)
        subject_trigger = str(run_cfg.get("subject_trigger", "")).strip()
        subject_class = str(run_cfg.get("subject_class", "person")).strip()
        if subject_trigger:
            p_cur = str(run_cfg.get("prompt", "")).strip()
            if subject_trigger not in p_cur:
                run_cfg["prompt"] = f"{subject_trigger} {subject_class}, {p_cur}" if p_cur else f"portrait photo of {subject_trigger} {subject_class}"
            neg_cur = str(run_cfg.get("negative_prompt", "")).strip()
            id_guard = "mismatched face, extra people, identity drift, morphed features"
            run_cfg["negative_prompt"] = f"{neg_cur}, {id_guard}" if neg_cur else id_guard
        spot_box: tuple[int, int, int, int] | None = None
        if has_spot and work_src is not None and spot is not None:
            run_src = tmpdir / "spot_in.png"
            run_out = tmpdir / "spot_out.png"
            spot_box = crop_spot_patch(work_src, spot, run_src)
            if str(spot.get("prompt", "")).strip():
                run_cfg["prompt"] = str(spot.get("prompt", "")).strip()
            run_cfg["hires_scale"] = 1
            emit_progress(0.15, "Spot Region Edit", f"Processing {spot_box[2]}×{spot_box[3]} px region…")

        requested_node = str(run_cfg.get("node", "auto"))
        node = resolve_compute_node(requested_node, run_cfg, require_diffusers=True)
        fallback_note = ""
        if node in NODE_SPECS:
            try:
                engine, seed = generate_image_remote_gpu(node, run_src, run_out, run_cfg)
            except Exception as exc:
                if requested_node == "auto" and run_src is not None:
                    fallback_note = f" (local fallback: {redact(str(exc))})"
                    node = "local"
                    engine, seed = generate_image_local_fallback(run_src, run_out, run_cfg)
                else:
                    emit({"type": "error", "message": redact(str(exc))})
                    return 1
        else:
            if run_src is None:
                emit({"type": "error", "message": "Text-to-Image requires a configured GPU node with Diffusers in ~/.config/barista/ai_fleet.json."})
                return 1
            engine, seed = generate_image_local_fallback(run_src, run_out, run_cfg)

        if has_spot and work_src is not None and spot is not None and spot_box is not None and run_out.exists():
            composite_spot_patch(work_src, run_out, spot_box, float(spot.get("feather", 0.14)), output)
            engine = f"Spot Region · {engine}"
        elif bool(run_cfg.get("identity_detail_pass", False)) and output.exists() and node in NODE_SPECS:
            emit_progress(0.84, "Anatomy Face Detail Pass", "Refining detected face/profile at high resolution…")
            if run_face_detail_pass(node, output, run_cfg):
                engine = f"{engine} + Detail Pass"

    elapsed = int((time.monotonic() - t0) * 1000)
    if bool(cfg.get("record_library", True)):
        w, h = media_dimensions(output)
        record_library_entry({
            "id": str(uuid.uuid4()),
            "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "kind": "gen_image",
            "output_path": str(output),
            "source_path": str(source) if source else "",
            "engine": engine + fallback_note,
            "node": node,
            "preset": str(cfg.get("model", "auto")),
            "scale": int(cfg.get("hires_scale", 1)),
            "prompt": str(cfg.get("prompt", "")).strip(),
            "seed": seed,
            "width": w,
            "height": h,
            "elapsed_ms": elapsed,
        })

    emit_progress(1.0, "Complete", engine)
    emit({
        "type": "result",
        "ok": True,
        "output": str(output),
        "node": node,
        "engine": engine + fallback_note,
        "seed": seed,
        "elapsed_ms": elapsed,
    })
    return 0


def summarize_remote_error(err: str, out: str = "", max_chars: int = 520) -> str:
    """Extracts the real Python exception/traceback from noisy Windows SSH/PowerShell
    stderr by stripping CLIXML progress blocks, FutureWarnings, and tqdm bars."""
    raw = (err or "") + ("\n" + out if out else "")
    cleaned_lines: list[str] = []
    for ln in raw.splitlines():
        s = ln.strip()
        if not s:
            continue
        if s.startswith("#< CLIXML") or s.startswith("<Objs ") or s.startswith("</Objs>"):
            continue
        if any(tok in s for tok in (
            "NOTE: Redirects are currently not supported",
            "FutureWarning:",
            "UserWarning:",
            "warnings.warn(",
            "Loading pipeline components",
            "Loading checkpoint shards",
            "it/s]",
            "s/it]",
            "Fetching ",
            "Preparing modules for first use",
        )):
            continue
        cleaned_lines.append(s)
    if not cleaned_lines:
        return redact(raw.strip()[-max_chars:])
    # Prefer the tail containing Traceback + final Exception line
    tail = "\n".join(cleaned_lines[-10:])
    if len(tail) > max_chars:
        tail = "…" + tail[-(max_chars - 1):]
    return redact(tail)


def enrich_video_motion_prompt(
    prompt: str,
    negative: str,
    cfg: dict[str, Any],
    is_wan: bool,
    is_ltx: bool,
    guidance: float,
) -> tuple[str, str, float]:
    """Translates Motion Energy, Camera Move, and Subject Action controls into
    high-signal temporal/choreography cues and model-optimal CFG."""
    energy = str(cfg.get("motion_energy", "dynamic")).lower()
    cam = str(cfg.get("camera_move", "auto")).lower()
    action = str(cfg.get("subject_action", "auto")).lower()

    cam_phrases = {
        "handheld_follow": "steady eye-level handheld camera gently following the subject with realistic natural movement",
        "orbit_360": "slow steady camera arc moving smoothly around the subject with realistic depth parallax",
        "dolly_in": "slow subtle camera push-in keeping sharp natural focus on the subject",
        "dolly_out": "gentle unhurried pull-back camera revealing the subject and surrounding space",
        "tracking_pan": "smooth eye-level lateral follow shot keeping pace naturally alongside the subject",
        "crane_rise": "subtle upward camera tilt revealing full-body posture and environment",
        "whip_dynamic": "natural documentary-style camera follow responding organically to body movement",
        "locked_tripod": "steady locked-off cinema tripod frame with all movement coming naturally from the subject",
    }
    action_phrases = {
        "turn_to_camera": "the subject turns head and shoulders naturally toward the camera, relaxed expression, authentic eye contact",
        "walking_stride": "the subject walks forward at a natural unhurried pace with relaxed posture, natural arm swing, and realistic fabric movement",
        "expressive_talk": "natural everyday body language, relaxed hand gestures, subtle facial expression shifts, authentic posture",
        "hair_wind": "gentle breeze moving naturally through hair and clothing, calm breathing, slight relaxed shift in weight",
        "dance_spin": "casual natural half-turn and relaxed sway with fluid weight transfer and natural arm placement",
        "athletic_action": "confident active full-body stride and natural movement with crisp anatomy and realistic momentum",
    }
    energy_phrases = {
        "subtle": "calm lifelike breathing, subtle micro-expressions, natural stillness without freezing",
        "natural": "natural unhurried human movement, realistic weight shift, authentic documentary motion",
        "dynamic": "fluid lifelike full-body movement, realistic posture transition, natural hair and clothing physics",
        "cinematic_action": "brisk expressive full-body movement, realistic momentum and stride, sharp anatomical continuity",
    }

    extras: list[str] = []
    if action in action_phrases:
        extras.append(action_phrases[action])
    if cam in cam_phrases:
        extras.append(cam_phrases[cam])
    if energy in energy_phrases:
        extras.append(energy_phrases[energy])

    final_prompt = prompt
    for ex in extras:
        if ex.lower() not in final_prompt.lower():
            final_prompt = f"{final_prompt}, {ex}" if final_prompt else ex

    final_neg = negative
    if energy in ("dynamic", "cinematic_action") and "frozen pose" not in final_neg.lower():
        final_neg = f"{final_neg}, frozen pose, static image, stiff motionless body, slideshow"

    # Slightly relax overly-rigid CFG when user asks for dynamic/action motion so diffusion isn't clamped to Frame 1
    adj_guidance = guidance
    if energy == "cinematic_action":
        adj_guidance = min(adj_guidance, 4.2 if is_wan else (3.5 if is_ltx else adj_guidance))
    elif energy == "dynamic":
        adj_guidance = min(adj_guidance, 5.0 if is_wan else (4.2 if is_ltx else adj_guidance))
    elif energy == "subtle":
        adj_guidance = max(adj_guidance, 5.5 if is_wan else adj_guidance)

    return final_prompt, final_neg, adj_guidance


def pick_gen_video_model(vmodels: list[str], requested: str, prefer_flf: bool = False, prefer_v2v: bool = False) -> str:
    req = requested.lower()
    if req and req != "auto":
        for m in vmodels:
            if req in m.lower():
                return m
    if prefer_flf:
        prefs = ("flf2v", "ltx", "wan2.2", "wan")
    elif prefer_v2v:
        # LTXConditionPipeline supports true V2V natively; Wan2.2-TI2V-5B is 48ch TI2V and fails in WanVideoToVideoPipeline.
        prefs = ("ltx", "wan2.1", "wan")
    else:
        prefs = ("wan2.2", "wan2.1", "ltx", "wan", "svd")
    for pref in prefs:
        for m in vmodels:
            if pref in m.lower():
                return m
    return vmodels[0]


def extract_last_frame(video: Path, tmpdir: Path) -> Path:
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required to extract the final frame.")
    out = tmpdir / "last_frame.png"
    # `-update 1` without `-frames:v 1` writes every frame from -0.35s through true EOF,
    # guaranteeing the exact final frame with zero backward stutter at the extension seam.
    proc = subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-sseof", "-0.35", "-i", str(video), "-update", "1", str(out)],
        capture_output=True, text=True,
    )
    if proc.returncode != 0 or not out.exists():
        # Fallback for very short clips (<0.35s)
        subprocess.run(
            [FFMPEG, "-y", "-v", "error", "-i", str(video), "-update", "1", str(out)],
            capture_output=True, text=True, check=True,
        )
    return out


def concat_videos_seamless(clip_a: Path, clip_b: Path, output: Path, codec: str = "hevc") -> None:
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required to concatenate videos.")
    meta = probe_video_meta(clip_a)
    w = max(320, (int(meta["width"] or 768) // 2) * 2)
    h = max(240, (int(meta["height"] or 512) // 2) * 2)
    fps = max(16, min(60, int(round(meta["fps"] or 24))))
    if codec == "h264":
        vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"]
    else:
        vcodec = ["-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"]
    # Drop duplicate frame 0 of clip_b (identical to clip_a's final frame) and crop-fill to clip_a's
    # exact canvas so mod-32 rounding never introduces thin black bars at the extension seam.
    keep_audio = has_audio_stream(clip_a)
    if keep_audio:
        fc = (
            f"[0:v]scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},fps={fps},format=yuv420p,setsar=1[v0];"
            f"[1:v]select='gte(n,1)',setpts=PTS-STARTPTS,scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},fps={fps},format=yuv420p,setsar=1[v1];"
            "[v0][v1]concat=n=2:v=1:a=0[v];"
            "[0:a]aresample=async=1,apad[a]"
        )
        cmd = (
            [FFMPEG, "-y", "-v", "error", "-i", str(clip_a), "-i", str(clip_b),
             "-filter_complex", fc, "-map", "[v]", "-map", "[a]", "-shortest"]
            + vcodec + ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(output)]
        )
    else:
        fc = (
            f"[0:v]scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},fps={fps},format=yuv420p,setsar=1[v0];"
            f"[1:v]select='gte(n,1)',setpts=PTS-STARTPTS,scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},fps={fps},format=yuv420p,setsar=1[v1];"
            "[v0][v1]concat=n=2:v=1:a=0[v]"
        )
        cmd = (
            [FFMPEG, "-y", "-v", "error", "-i", str(clip_a), "-i", str(clip_b),
             "-filter_complex", fc, "-map", "[v]"]
            + vcodec + ["-movflags", "+faststart", str(output)]
        )
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not output.exists():
        raise RuntimeError(f"Clip concatenation failed: {redact(proc.stderr.strip()[:300])}")


def has_audio_stream(media_path: Path) -> bool:
    if not FFPROBE:
        return False
    proc = subprocess.run(
        [FFPROBE, "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_type",
         "-of", "csv=p=0", str(media_path)],
        capture_output=True, text=True,
    )
    return proc.returncode == 0 and "audio" in proc.stdout.lower()


def extract_first_frame(media_path: Path, tmpdir: Path, stem: str = "first") -> Path:
    if media_path.suffix.lower() not in VIDEO_EXTS:
        return media_path
    out = tmpdir / f"{stem}_first.png"
    subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-i", str(media_path), "-frames:v", "1", str(out)],
        capture_output=True, text=True, check=True,
    )
    return out


def extract_hero_frame(media_path: Path, tmpdir: Path, stem: str = "hero") -> Path:
    if media_path.suffix.lower() not in VIDEO_EXTS:
        return media_path
    meta = probe_video_meta(media_path)
    dur = float(meta.get("duration") or 0.0)
    ts = max(0.0, min(dur * 0.35, max(0.0, dur - 0.1))) if dur > 0.3 else 0.0
    out = tmpdir / f"{stem}_hero.png"
    proc = subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-ss", f"{ts:.3f}", "-i", str(media_path), "-frames:v", "1", str(out)],
        capture_output=True, text=True,
    )
    if proc.returncode != 0 or not out.exists():
        return extract_first_frame(media_path, tmpdir, stem)
    return out


def image_to_still_clip(image_path: Path, output: Path, duration: float, fps: int,
                        w: int, h: int, codec: str = "hevc") -> Path:
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required to convert images into clips.")
    vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"] if codec == "h264" else [
        "-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"
    ]
    vf = f"scale={w}:{h}:force_original_aspect_ratio=decrease,pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,fps={fps},format=yuv420p,setsar=1"
    proc = subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-loop", "1", "-t", f"{max(0.5, duration):.3f}",
         "-i", str(image_path), "-vf", vf] + vcodec + ["-movflags", "+faststart", str(output)],
        capture_output=True, text=True,
    )
    if proc.returncode != 0 or not output.exists():
        raise RuntimeError(f"Still-to-clip conversion failed: {redact(proc.stderr.strip()[:300])}")
    return output


def concat_video_sequence(clips: list[Path], output: Path, codec: str = "hevc",
                          preserve_audio: bool = True, xfade_sec: float = 0.0) -> None:
    """Normalizes and concatenates N video clips into one seamless video with optional audio & xfade."""
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required to stitch multiple videos.")
    if not clips:
        raise RuntimeError("No clips provided to stitch.")
    if len(clips) == 1:
        shutil.copy2(clips[0], output)
        return

    meta0 = probe_video_meta(clips[0])
    w = max(320, (int(meta0.get("width") or 1280) // 2) * 2)
    h = max(240, (int(meta0.get("height") or 720) // 2) * 2)
    if max(w, h) > 1920:
        s = 1920.0 / max(w, h)
        w = max(320, (int(round(w * s)) // 2) * 2)
        h = max(240, (int(round(h * s)) // 2) * 2)
    fps = max(16, min(60, int(round(meta0.get("fps") or 24))))

    vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"] if codec == "h264" else [
        "-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"
    ]

    metas = [probe_video_meta(c) for c in clips]
    durs = [max(0.2, float(m.get("duration") or 2.0)) for m in metas]
    audio_flags = [has_audio_stream(c) for c in clips] if preserve_audio else [False] * len(clips)
    any_audio = any(audio_flags)

    cmd = [FFMPEG, "-y", "-v", "error"]
    for c in clips:
        cmd += ["-i", str(c)]

    fc_parts: list[str] = []
    for idx in range(len(clips)):
        fc_parts.append(
            f"[{idx}:v]scale={w}:{h}:force_original_aspect_ratio=decrease,"
            f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,fps={fps},format=yuv420p,setsar=1,setpts=PTS-STARTPTS[v{idx}]"
        )
        if any_audio:
            if audio_flags[idx]:
                fc_parts.append(
                    f"[{idx}:a]aformat=sample_fmts=fltp:sample_rates=48000:channel_layouts=stereo,"
                    f"asetpts=PTS-STARTPTS[a{idx}]"
                )
            else:
                fc_parts.append(
                    f"anullsrc=r=48000:cl=stereo:d={durs[idx]:.3f},asetpts=PTS-STARTPTS[a{idx}]"
                )

    if xfade_sec > 0.05 and len(clips) >= 2:
        # Chain xfade transitions cleanly between adjacent clips
        cur_v = "v0"
        cur_a = "a0"
        cum_dur = durs[0]
        for idx in range(1, len(clips)):
            eff_fade = min(xfade_sec, durs[idx - 1] * 0.4, durs[idx] * 0.4)
            eff_fade = max(0.15, eff_fade)
            offset = max(0.05, cum_dur - eff_fade)
            nxt_v = f"xv{idx}"
            fc_parts.append(
                f"[{cur_v}][v{idx}]xfade=transition=fade:duration={eff_fade:.3f}:offset={offset:.3f}[{nxt_v}]"
            )
            cur_v = nxt_v
            if any_audio:
                nxt_a = f"xa{idx}"
                fc_parts.append(f"[{cur_a}][a{idx}]acrossfade=d={eff_fade:.3f}[{nxt_a}]")
                cur_a = nxt_a
            cum_dur = cum_dur + durs[idx] - eff_fade
        v_map = f"[{cur_v}]"
        a_map = f"[{cur_a}]" if any_audio else None
    else:
        if any_audio:
            interleaved = "".join(f"[v{i}][a{i}]" for i in range(len(clips)))
            fc_parts.append(f"{interleaved}concat=n={len(clips)}:v=1:a=1[vout][aout]")
            v_map, a_map = "[vout]", "[aout]"
        else:
            v_in = "".join(f"[v{i}]" for i in range(len(clips)))
            fc_parts.append(f"{v_in}concat=n={len(clips)}:v=1:a=0[vout]")
            v_map, a_map = "[vout]", None

    cmd += ["-filter_complex", ";".join(fc_parts), "-map", v_map]
    if a_map:
        cmd += ["-map", a_map, "-c:a", "aac", "-b:a", "192k"]
    cmd += vcodec + ["-movflags", "+faststart", str(output)]

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not output.exists():
        raise RuntimeError(f"Multi-clip stitch failed: {redact(proc.stderr.strip()[:400])}")


def build_context_collage_and_dna(frames: list[Path], tmpdir: Path) -> tuple[Path, Path, str]:
    """Builds a contact-sheet collage for VLM inspection plus a palette-harmonized
    multi-source seed frame that blends visual DNA from all input videos/images."""
    from PIL import Image, ImageStat

    imgs = [Image.open(f).convert("RGB") for f in frames]
    base = imgs[0].copy()
    bw, bh = base.size
    # Cap seed frame cleanly for diffusion / motion
    if max(bw, bh) > 1280:
        scale = 1280.0 / max(bw, bh)
        bw = max(256, (int(round(bw * scale)) // 8) * 8)
        bh = max(256, (int(round(bh * scale)) // 8) * 8)
        base = base.resize((bw, bh), Image.Resampling.LANCZOS)

    # 1. Contact-sheet collage (up to 6 sources in a clean 2-col or 3-col grid)
    sample_imgs = imgs[:6]
    cols = min(3, len(sample_imgs))
    rows = (len(sample_imgs) + cols - 1) // cols
    cell = 320
    collage = Image.new("RGB", (cols * cell, rows * cell), (18, 18, 22))
    for i, im in enumerate(sample_imgs):
        thumb = im.copy()
        thumb.thumbnail((cell, cell), Image.Resampling.LANCZOS)
        r, c = divmod(i, cols)
        ox = c * cell + (cell - thumb.width) // 2
        oy = r * cell + (cell - thumb.height) // 2
        collage.paste(thumb, (ox, oy))
    collage_path = tmpdir / "context_collage.jpg"
    collage.save(collage_path, format="JPEG", quality=86)

    # 2. Palette & luminance harmonization across all inputs -> fused seed image
    stats = [ImageStat.Stat(im) for im in imgs]
    target_mean = [sum(st.mean[ch] for st in stats) / len(stats) for ch in range(3)]
    target_std = [max(12.0, sum(st.stddev[ch] for st in stats) / len(stats)) for ch in range(3)]
    src_stat = stats[0]

    # Harmonize base frame color distribution toward average across all reference clips
    r_ch, g_ch, b_ch = base.split()
    out_channels = []
    for idx_ch, ch in enumerate((r_ch, g_ch, b_ch)):
        sm = src_stat.mean[idx_ch]
        ss = max(12.0, src_stat.stddev[idx_ch])
        tm = target_mean[idx_ch]
        ts = target_std[idx_ch]
        # 55% pull toward multi-source shared palette so composition stays intact
        lut = [
            max(0, min(255, int(round((v - sm) * (1.0 + 0.55 * (ts / ss - 1.0)) + sm + 0.55 * (tm - sm)))))
            for v in range(256)
        ]
        out_channels.append(ch.point(lut))
    harmonized = Image.merge("RGB", tuple(out_channels))

    # Subtle atmospheric overlay blend (16%) with secondary reference texture/lighting
    if len(imgs) > 1:
        sec = imgs[1].resize((bw, bh), Image.Resampling.LANCZOS)
        harmonized = Image.blend(harmonized, sec, 0.18)

    fused_seed_path = tmpdir / "fused_context_seed.png"
    harmonized.save(fused_seed_path, format="PNG")

    avg_luma = 0.299 * target_mean[0] + 0.587 * target_mean[1] + 0.114 * target_mean[2]
    warmth = target_mean[0] - target_mean[2]
    mood_bits = []
    mood_bits.append("low-key moody lighting" if avg_luma < 85 else ("bright airy lighting" if avg_luma > 165 else "balanced natural lighting"))
    if warmth > 18:
        mood_bits.append("warm amber palette")
    elif warmth < -18:
        mood_bits.append("cool cyan-indigo palette")
    else:
        mood_bits.append("neutral cinematic tones")
    dna_summary = ", ".join(mood_bits)
    return collage_path, fused_seed_path, dna_summary


def generate_video_neural_i2v(node_id: str, source_frame: Path, output: Path, cfg: dict[str, Any],
                              end_frame: Path | None = None) -> tuple[str, int]:
    """Runs local CUDA BF16/FP16 Neural Image-to-Video or First+Last Frame Bridge
    on Wan 2.2, Wan 2.1 (I2V / FLF2V), LTX-Video, or SVD."""
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    py_exe = probe.get("python_diffusers")
    vmodels = probe.get("gen_video_models", [])
    if not probe.get("reachable") or not py_exe or not vmodels:
        raise RuntimeError(f"No neural video diffusion model installed on {spec['label']}.")

    chosen_model = pick_gen_video_model(vmodels, str(cfg.get("video_model", "auto")), prefer_flf=(end_frame is not None))
    prompt = str(cfg.get("prompt", "")).strip() or "smooth cinematic camera motion, natural lighting, realistic movement"
    negative = str(cfg.get("negative_prompt", "")).strip() or "worst quality, inconsistent motion, jittery, distorted, static"
    is_wan = "wan" in chosen_model.lower()
    is_ltx = "ltx" in chosen_model.lower()
    fps = 16 if (is_wan and "wan2.1" in chosen_model.lower()) else max(16, min(24, int(cfg.get("fps", 24))))
    duration = max(2.0, min(8.0, float(cfg.get("duration", 3.5))))
    if is_wan:
        # Wan expects 4k + 1 frames (up to 121 frames for 5s @ 24fps on Wan 2.2 5B).
        num_frames = max(33, min(121, int((duration * fps // 4) * 4 + 1)))
    else:
        # LTX expects 8k + 1 frames (49, 65, 81, 97, 121).
        num_frames = max(25, min(121, int((duration * fps // 8) * 8 + 1)))
    steps = max(12, min(40, int(cfg.get("steps", 28))))
    guidance = max(1.0, min(10.0, float(cfg.get("guidance", 5.0))))
    prompt, negative, guidance = enrich_video_motion_prompt(prompt, negative, cfg, is_wan, is_ltx, guidance)
    seed = int(cfg.get("seed", -1))
    if seed < 0:
        seed = random.randint(1, 2_147_483_000)

    job_id = f"genvid_{int(time.time() * 1000)}_{os.getpid()}"
    stage_dir = spec["stage_dir"]
    remote_in = f"{stage_dir}\\{job_id}_in.png"
    remote_end = f"{stage_dir}\\{job_id}_end.png"
    remote_out = f"{stage_dir}\\{job_id}_out.mp4"
    remote_script = f"{stage_dir}\\{job_id}_run.py"
    remote_files = [remote_in, remote_end, remote_out, remote_script]

    try:
        with tempfile.TemporaryDirectory(prefix="barista-neural-i2v-") as td:
            tmpdir = Path(td)
            run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{stage_dir}' | Out-Null", timeout=12)
            rc_up, err_up = scp_transfer(str(source_frame), f"{spec['ssh']}:{remote_in.replace(chr(92), '/')}", timeout=60)
            if rc_up != 0:
                raise RuntimeError(f"Upload failed: {err_up}")
            has_end = end_frame is not None and end_frame.exists()
            if has_end and end_frame is not None:
                rc_end, err_end = scp_transfer(str(end_frame), f"{spec['ssh']}:{remote_end.replace(chr(92), '/')}", timeout=60)
                if rc_end != 0:
                    raise RuntimeError(f"End frame upload failed: {err_end}")

            lora_local = str(cfg.get("video_lora_path") or cfg.get("lora_path") or "").strip()
            lora_weight = float(cfg.get("lora_weight", 0.85))
            remote_lora = ""
            if lora_local:
                lp = Path(lora_local).expanduser()
                if lp.is_file():
                    remote_lora = f"{stage_dir}\\{job_id}_lora{lp.suffix}"
                    remote_files.append(remote_lora)
                    emit_progress(0.16, f"Uploading Video LoRA to {spec['label']}", lp.name)
                    rc_l, err_l = scp_transfer(str(lp), f"{spec['ssh']}:{remote_lora.replace(chr(92), '/')}", timeout=90)
                    if rc_l != 0:
                        raise RuntimeError(f"Video LoRA upload failed: {err_l}")
                else:
                    remote_lora = lora_local

            worker_py = f"""
import os, torch
from PIL import Image
from diffusers.utils import export_to_video

model_dir = {chosen_model!r}
remote_lora = {remote_lora!r}
lora_weight = {lora_weight!r}
device = "cuda" if torch.cuda.is_available() else "cpu"
img = Image.open({remote_in!r}).convert("RGB")
end_img = Image.open({remote_end!r}).convert("RGB") if {has_end!r} and os.path.isfile({remote_end!r}) else None
gen = torch.Generator(device=device).manual_seed({seed})
low = model_dir.lower()

def maybe_apply_lora(p):
    if remote_lora and os.path.exists(remote_lora):
        try:
            # Guard against loading an image-only (SDXL UNet) LoRA into a video Transformer pipeline
            if remote_lora.lower().endswith(".safetensors"):
                from safetensors import safe_open
                with safe_open(remote_lora, framework="pt", device="cpu") as sf:
                    keys = list(sf.keys())[:24]
                has_unet = any(k.startswith("unet.") or ".unet." in k for k in keys)
                if has_unet and hasattr(p, "transformer") and not hasattr(p, "unet"):
                    print("BARISTA_VID_LORA_SKIP", "Image UNet LoRA skipped for video transformer (use 2-Stage Keyframe -> Video for SDXL/Flux LoRAs)")
                    return
            p.load_lora_weights(remote_lora)
            if hasattr(p, "fuse_lora"):
                p.fuse_lora(lora_scale=float(lora_weight))
        except Exception as _le:
            print("BARISTA_VID_LORA_WARN", str(_le))

def fit_dims(im, max_area, mod):
    w, h = im.size
    aspect = w / max(h, 1)
    nh = int(round((max_area / max(aspect, 0.25)) ** 0.5 / mod)) * mod
    nw = int(round(nh * aspect / mod)) * mod
    return max(mod * 8, nw), max(mod * 8, nh)

if "wan" in low:
    from diffusers import WanImageToVideoPipeline
    pipe = WanImageToVideoPipeline.from_pretrained(model_dir, torch_dtype=torch.bfloat16, local_files_only=True)
    maybe_apply_lora(pipe)
    if "14b" in low:
        pipe.enable_model_cpu_offload()
    else:
        pipe = pipe.to(device)
    if hasattr(pipe, "vae") and hasattr(pipe.vae, "enable_tiling"):
        pipe.vae.enable_tiling()
    vae_sp = int(getattr(pipe, "vae_scale_factor_spatial", 8))
    patch_sz = pipe.transformer.config.patch_size
    p_sp = int(patch_sz[1] if isinstance(patch_sz, (list, tuple)) and len(patch_sz) >= 2 else 2)
    wan_mod = max(16, vae_sp * p_sp)
    max_area = (1280 * 704) if ("720" in low or "5b" in low) else (832 * 480)
    tw, th = fit_dims(img, max_area, wan_mod)
    img = img.resize((tw, th), Image.Resampling.LANCZOS)
    kwargs = dict(
        image=img,
        prompt={prompt!r},
        negative_prompt={negative!r},
        width=tw,
        height=th,
        num_frames={num_frames},
        num_inference_steps={steps},
        guidance_scale={guidance},
        generator=gen,
    )
    if end_img is not None and getattr(pipe, "image_encoder", None) is not None:
        kwargs["last_image"] = end_img.resize((tw, th), Image.Resampling.LANCZOS)
    frames = pipe(**kwargs).frames[0]
elif "ltx" in low:
    tw, th = fit_dims(img, 768 * 512, 32)
    img = img.resize((tw, th), Image.Resampling.LANCZOS)
    if end_img is not None:
        from diffusers import LTXConditionPipeline
        from diffusers.pipelines.ltx.pipeline_ltx_condition import LTXVideoCondition
        pipe = LTXConditionPipeline.from_pretrained(model_dir, torch_dtype=torch.bfloat16, local_files_only=True).to(device)
        maybe_apply_lora(pipe)
        if hasattr(pipe, "vae") and hasattr(pipe.vae, "enable_tiling"):
            pipe.vae.enable_tiling()
        end_img = end_img.resize((tw, th), Image.Resampling.LANCZOS)
        conds = [
            LTXVideoCondition(image=img, frame_index=0),
            LTXVideoCondition(image=end_img, frame_index={num_frames} - 1),
        ]
        frames = pipe(
            conditions=conds,
            prompt={prompt!r},
            negative_prompt={negative!r},
            width=tw,
            height=th,
            num_frames={num_frames},
            frame_rate={fps},
            num_inference_steps={steps},
            guidance_scale={guidance},
            decode_timestep=0.05,
            decode_noise_scale=0.025,
            generator=gen,
        ).frames[0]
    else:
        from diffusers import LTXImageToVideoPipeline
        pipe = LTXImageToVideoPipeline.from_pretrained(model_dir, torch_dtype=torch.bfloat16, local_files_only=True).to(device)
        maybe_apply_lora(pipe)
        if hasattr(pipe, "vae") and hasattr(pipe.vae, "enable_tiling"):
            pipe.vae.enable_tiling()
        frames = pipe(
            image=img,
            prompt={prompt!r},
            negative_prompt={negative!r},
            width=tw,
            height=th,
            num_frames={num_frames},
            frame_rate={fps},
            num_inference_steps={steps},
            guidance_scale={guidance},
            decode_timestep=0.05,
            decode_noise_scale=0.025,
            generator=gen,
        ).frames[0]
else:
    from diffusers import StableVideoDiffusionPipeline
    pipe = StableVideoDiffusionPipeline.from_pretrained(model_dir, torch_dtype=torch.float16, local_files_only=True).to(device)
    img = img.resize((1024, 576), Image.Resampling.LANCZOS)
    frames = pipe(img, num_frames=25, decode_chunk_size=8, generator=gen).frames[0]

export_to_video(frames, {remote_out!r}, fps={fps})
print("BARISTA_I2V_OK", len(frames))
"""
            local_script = tmpdir / "run_i2v.py"
            local_script.write_text(worker_py, encoding="utf-8")
            rc_sc, err_sc = scp_transfer(str(local_script), f"{spec['ssh']}:{remote_script.replace(chr(92), '/')}", timeout=30)
            if rc_sc != 0:
                raise RuntimeError(f"Script upload failed: {err_sc}")

            model_label = Path(chosen_model.replace("\\", "/")).name
            stage_label = f"Neural FLF Bridge on {spec['label']}" if has_end else f"Neural I2V on {spec['label']}"
            emit_progress(0.30, stage_label, f"Synthesizing {num_frames} frames with {model_label}…")
            rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' -X utf8 '{remote_script}'", timeout=900, retries=1)
            if rc != 0 or "BARISTA_I2V_OK" not in out:
                raise RuntimeError(f"Neural video generation failed: {summarize_remote_error(err, out)}")

            emit_progress(0.84, "Downloading Generated Video", f"Pulling {model_label} clip from {spec['label']}…")
            rc_dl, err_dl = scp_transfer(f"{spec['ssh']}:{remote_out.replace(chr(92), '/')}", str(output), timeout=120)
            if rc_dl != 0 or not output.exists():
                raise RuntimeError(f"Download failed: {err_dl}")
            tag = "FLF Bridge" if has_end else "Neural I2V"
            return f"{spec['label']} · {model_label} ({tag})", seed
    finally:
        cleanup_remote(spec["ssh"], remote_files)


def generate_video_neural_i2v_with_fallback(
    node_id: str,
    source_frame: Path,
    output: Path,
    cfg: dict[str, Any],
    end_frame: Path | None = None,
) -> tuple[str, int]:
    """Runs Neural I2V / FLF Bridge and, if the primary video model fails on a node with
    multiple video models (e.g. Wan 2.2 + LTX-Video), automatically retries on the alternate
    neural video model before raising — never silently degrading to a 2D FFmpeg wipe/zoom."""
    try:
        return generate_video_neural_i2v(node_id, source_frame, output, cfg, end_frame=end_frame)
    except Exception as first_exc:
        probe = probe_remote_node(node_id)
        vmodels = list(probe.get("gen_video_models") or [])
        primary = pick_gen_video_model(vmodels, str(cfg.get("video_model", "auto")), prefer_flf=(end_frame is not None))
        alternates = [m for m in vmodels if m != primary]
        if alternates:
            alt_cfg = dict(cfg)
            alt_cfg["video_model"] = alternates[0]
            emit_progress(0.28, "Retrying with Alternate Neural Video Model", f"Switching to {Path(alternates[0].replace(chr(92), '/')).name}…")
            try:
                return generate_video_neural_i2v(node_id, source_frame, output, alt_cfg, end_frame=end_frame)
            except Exception as second_exc:
                raise RuntimeError(f"{first_exc} | Alternate model failed: {second_exc}") from second_exc
        raise


def generate_video_neural_v2v(
    node_id: str,
    source_video: Path,
    output: Path,
    cfg: dict[str, Any],
    anchor_frame: Path | None = None,
) -> tuple[str, int]:
    """True spatiotemporal neural Video-to-Video diffusion using WanVideoToVideoPipeline
    or LTXConditionPipeline on a configured GPU node, preserving original audio when requested."""
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    py_exe = probe.get("python_diffusers")
    vmodels = probe.get("gen_video_models", [])
    if not probe.get("reachable") or not py_exe or not vmodels:
        raise RuntimeError(f"No neural video diffusion model installed on {spec['label']}. Install LTX-Video or Wan 2.2 in AI Studio.")
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required for neural V2V frame extraction.")

    chosen_model = pick_gen_video_model(vmodels, str(cfg.get("video_model", "auto")), prefer_v2v=True)
    if "ti2v" in chosen_model.lower():
        ltx_cand = next((m for m in vmodels if "ltx" in m.lower()), None)
        if ltx_cand:
            chosen_model = ltx_cand
    is_wan = "wan" in chosen_model.lower()
    is_ltx = "ltx" in chosen_model.lower()
    prompt = str(cfg.get("prompt", "")).strip() or "cinematic high-detail transformation, cohesive lighting, smooth motion"
    negative = str(cfg.get("negative_prompt", "")).strip() or "blurry, flickering, artifacts, distorted, low quality"
    strength = max(0.25, min(0.90, float(cfg.get("strength", 0.60))))
    fps = 16 if (is_wan and "wan2.1" in chosen_model.lower()) else max(16, min(24, int(cfg.get("fps", 24))))
    duration = max(2.0, min(6.0, float(cfg.get("duration", 3.5))))
    max_frames = max(25, min(97, int((duration * fps // 8) * 8 + 1)))
    steps = max(14, min(40, int(cfg.get("steps", 28))))
    guidance = max(1.0, min(10.0, float(cfg.get("guidance", 5.0))))
    prompt, negative, guidance = enrich_video_motion_prompt(prompt, negative, cfg, is_wan, is_ltx, guidance)
    preserve_audio = bool(cfg.get("preserve_audio", True))
    seed = int(cfg.get("seed", -1))
    if seed < 0:
        seed = random.randint(1, 2_147_483_000)

    job_id = f"v2v_{int(time.time() * 1000)}_{os.getpid()}"
    stage_dir = spec["stage_dir"]
    remote_job_dir = f"{stage_dir}\\{job_id}"
    remote_tar = f"{stage_dir}\\{job_id}_frames.tar"
    remote_out = f"{stage_dir}\\{job_id}_out.mp4"
    remote_script = f"{stage_dir}\\{job_id}_run.py"
    remote_cleanup = [remote_job_dir, remote_tar, remote_out, remote_script]

    try:
        with tempfile.TemporaryDirectory(prefix="barista-neural-v2v-") as td:
            tmpdir = Path(td)
            fdir = tmpdir / "frames"
            fdir.mkdir()
            emit_progress(0.10, "Sampling Source Video", f"Extracting up to {max_frames} frames @ {fps}fps…")
            p_ext = subprocess.run(
                [FFMPEG, "-y", "-v", "error", "-i", str(source_video),
                 "-vf", f"fps={fps}", "-frames:v", str(max_frames), "-qscale:v", "2", str(fdir / "f_%05d.jpg")],
                capture_output=True, text=True,
            )
            frames = sorted(fdir.glob("f_*.jpg"))
            if p_ext.returncode != 0 or len(frames) < 9:
                raise RuntimeError(f"Need at least 9 video frames for neural V2V ({redact(p_ext.stderr.strip())}).")
            # Align frame count to 8k+1 (or 4k+1 for Wan).
            step_mod = 4 if is_wan else 8
            aligned = ((len(frames) - 1) // step_mod) * step_mod + 1
            for extra in frames[aligned:]:
                extra.unlink(missing_ok=True)
            frames = frames[:aligned]

            tar_path = tmpdir / "frames.tar"
            subprocess.run(
                ["tar", "--exclude=._*", "--exclude=.DS_Store", "-cf", str(tar_path), "-C", str(fdir), "."],
                env={**os.environ, "COPYFILE_DISABLE": "1"},
                check=True,
            )
            emit_progress(0.20, f"Uploading {len(frames)} Frames", f"Sending clip to {spec['label']}…")
            run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{remote_job_dir}' | Out-Null", timeout=12)
            rc_up, err_up = scp_transfer(str(tar_path), f"{spec['ssh']}:{remote_tar.replace(chr(92), '/')}", timeout=120)
            if rc_up != 0:
                raise RuntimeError(f"Upload failed: {err_up}")

            lora_local = str(cfg.get("video_lora_path") or cfg.get("lora_path") or "").strip()
            lora_weight = float(cfg.get("lora_weight", 0.85))
            remote_lora = ""
            if lora_local:
                lp = Path(lora_local).expanduser()
                if lp.is_file():
                    remote_lora = f"{stage_dir}\\{job_id}_lora{lp.suffix}"
                    remote_cleanup.append(remote_lora)
                    rc_l, err_l = scp_transfer(str(lp), f"{spec['ssh']}:{remote_lora.replace(chr(92), '/')}", timeout=90)
                    if rc_l != 0:
                        raise RuntimeError(f"V2V LoRA upload failed: {err_l}")
                else:
                    remote_lora = lora_local

            remote_anchor = ""
            if anchor_frame is not None and anchor_frame.exists():
                remote_anchor = f"{stage_dir}\\{job_id}_anchor.png"
                remote_cleanup.append(remote_anchor)
                rc_a, err_a = scp_transfer(str(anchor_frame), f"{spec['ssh']}:{remote_anchor.replace(chr(92), '/')}", timeout=45)
                if rc_a != 0:
                    remote_anchor = ""

            worker_py = f"""
import glob, os, tarfile, torch
from PIL import Image
from diffusers.utils import export_to_video

job_dir = {remote_job_dir!r}
remote_lora = {remote_lora!r}
lora_weight = {lora_weight!r}
os.makedirs(job_dir, exist_ok=True)
with tarfile.open({remote_tar!r}, "r") as tf:
    tf.extractall(job_dir)

files = sorted(glob.glob(os.path.join(job_dir, "f_*.jpg")))
raw_frames = [Image.open(fp).convert("RGB") for fp in files]
model_dir = {chosen_model!r}
device = "cuda" if torch.cuda.is_available() else "cpu"
gen = torch.Generator(device=device).manual_seed({seed})
low = model_dir.lower()

def maybe_apply_lora(p):
    if remote_lora and os.path.exists(remote_lora):
        try:
            if remote_lora.lower().endswith(".safetensors"):
                from safetensors import safe_open
                with safe_open(remote_lora, framework="pt", device="cpu") as sf:
                    keys = list(sf.keys())[:24]
                has_unet = any(k.startswith("unet.") or ".unet." in k for k in keys)
                if has_unet and hasattr(p, "transformer") and not hasattr(p, "unet"):
                    print("BARISTA_V2V_LORA_SKIP", "Image UNet LoRA skipped for video transformer")
                    return
            p.load_lora_weights(remote_lora)
            if hasattr(p, "fuse_lora"):
                p.fuse_lora(lora_scale=float(lora_weight))
        except Exception as _le:
            print("BARISTA_V2V_LORA_WARN", str(_le))

def fit_dims(im, max_area, mod):
    w, h = im.size
    aspect = w / max(h, 1)
    nh = int(round((max_area / max(aspect, 0.25)) ** 0.5 / mod)) * mod
    nw = int(round(nh * aspect / mod)) * mod
    return max(mod * 8, nw), max(mod * 8, nh)

if "wan" in low:
    from diffusers import WanVideoToVideoPipeline
    pipe = WanVideoToVideoPipeline.from_pretrained(model_dir, torch_dtype=torch.bfloat16, local_files_only=True)
    maybe_apply_lora(pipe)
    if "14b" in low:
        pipe.enable_model_cpu_offload()
    else:
        pipe = pipe.to(device)
    if hasattr(pipe, "vae") and hasattr(pipe.vae, "enable_tiling"):
        pipe.vae.enable_tiling()
    vae_sp = int(getattr(pipe, "vae_scale_factor_spatial", 8))
    patch_sz = pipe.transformer.config.patch_size
    p_sp = int(patch_sz[1] if isinstance(patch_sz, (list, tuple)) and len(patch_sz) >= 2 else 2)
    wan_mod = max(16, vae_sp * p_sp)
    max_area = (1280 * 704) if ("720" in low or "5b" in low) else (832 * 480)
    tw, th = fit_dims(raw_frames[0], max_area, wan_mod)
    video_in = [im.resize((tw, th), Image.Resampling.LANCZOS) for im in raw_frames]
    out_frames = pipe(
        video=video_in,
        prompt={prompt!r},
        negative_prompt={negative!r},
        width=tw,
        height=th,
        strength={strength},
        num_inference_steps={steps},
        guidance_scale={guidance},
        generator=gen,
    ).frames[0]
else:
    from diffusers import LTXConditionPipeline
    from diffusers.pipelines.ltx.pipeline_ltx_condition import LTXVideoCondition
    pipe = LTXConditionPipeline.from_pretrained(model_dir, torch_dtype=torch.bfloat16, local_files_only=True).to(device)
    maybe_apply_lora(pipe)
    if hasattr(pipe, "vae") and hasattr(pipe.vae, "enable_tiling"):
        pipe.vae.enable_tiling()
    tw, th = fit_dims(raw_frames[0], 768 * 512, 32)
    video_in = [im.resize((tw, th), Image.Resampling.LANCZOS) for im in raw_frames]
    anchor_path = {remote_anchor!r}
    if anchor_path and os.path.isfile(anchor_path):
        anchor_im = Image.open(anchor_path).convert("RGB").resize((tw, th), Image.Resampling.LANCZOS)
        conds = [
            LTXVideoCondition(image=anchor_im, frame_index=0, strength=0.88),
            LTXVideoCondition(video=video_in, frame_index=0, strength=max(0.20, min(0.75, 1.0 - float({strength})))),
        ]
        try:
            out_frames = pipe(
                conditions=conds,
                prompt={prompt!r},
                negative_prompt={negative!r},
                width=tw,
                height=th,
                num_frames=len(video_in),
                frame_rate={fps},
                num_inference_steps={steps},
                guidance_scale={guidance},
                decode_timestep=0.05,
                decode_noise_scale=0.025,
                generator=gen,
            ).frames[0]
        except Exception:
            out_frames = pipe(
                video=video_in,
                denoise_strength={strength},
                prompt={prompt!r},
                negative_prompt={negative!r},
                width=tw,
                height=th,
                num_frames=len(video_in),
                frame_rate={fps},
                num_inference_steps={steps},
                guidance_scale={guidance},
                decode_timestep=0.05,
                decode_noise_scale=0.025,
                generator=gen,
            ).frames[0]
    else:
        out_frames = pipe(
            video=video_in,
            denoise_strength={strength},
            prompt={prompt!r},
            negative_prompt={negative!r},
            width=tw,
            height=th,
            num_frames=len(video_in),
            frame_rate={fps},
            num_inference_steps={steps},
            guidance_scale={guidance},
            decode_timestep=0.05,
            decode_noise_scale=0.025,
            generator=gen,
        ).frames[0]

export_to_video(out_frames, {remote_out!r}, fps={fps})
print("BARISTA_V2V_OK", len(out_frames))
"""
            local_script = tmpdir / "run_v2v.py"
            local_script.write_text(worker_py, encoding="utf-8")
            rc_sc, err_sc = scp_transfer(str(local_script), f"{spec['ssh']}:{remote_script.replace(chr(92), '/')}", timeout=30)
            if rc_sc != 0:
                raise RuntimeError(f"Script upload failed: {err_sc}")

            model_label = Path(chosen_model.replace("\\", "/")).name
            emit_progress(0.32, f"Neural V2V on {spec['label']}", f"Transforming {len(frames)} frames via {model_label} (strength {int(strength * 100)}%)…")
            rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' -X utf8 '{remote_script}'", timeout=900, retries=1)
            if rc != 0 or "BARISTA_V2V_OK" not in out:
                raise RuntimeError(f"Neural V2V failed: {summarize_remote_error(err, out)}")

            raw_mp4 = tmpdir / "raw_v2v.mp4"
            emit_progress(0.84, "Downloading Transformed Video", f"Pulling {model_label} V2V output…")
            rc_dl, err_dl = scp_transfer(f"{spec['ssh']}:{remote_out.replace(chr(92), '/')}", str(raw_mp4), timeout=120)
            if rc_dl != 0 or not raw_mp4.exists():
                raise RuntimeError(f"Download failed: {err_dl}")

            if preserve_audio:
                p_mux = subprocess.run(
                    [FFMPEG, "-y", "-v", "error", "-i", str(raw_mp4), "-i", str(source_video),
                     "-map", "0:v:0", "-map", "1:a:0?", "-c:v", "copy", "-c:a", "aac", "-shortest",
                     "-movflags", "+faststart", str(output)],
                    capture_output=True, text=True,
                )
                if p_mux.returncode != 0 or not output.exists():
                    shutil.copy2(raw_mp4, output)
            else:
                shutil.copy2(raw_mp4, output)
            return f"{spec['label']} · {model_label} (Neural V2V)", seed
    finally:
        cleanup_remote(spec["ssh"], remote_cleanup)


def generate_video_local_bridge(start_frame: Path, end_frame: Path, output: Path, cfg: dict[str, Any]) -> str:
    """Offline smooth optical-flow cross-morph bridge between Start Frame and End Frame."""
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required for local video bridge.")
    from PIL import Image
    duration = max(2.0, min(10.0, float(cfg.get("duration", 4.0))))
    fps = max(24, min(60, int(cfg.get("fps", 30))))
    codec = str(cfg.get("codec", "hevc"))
    look = str(cfg.get("look", "none"))
    with Image.open(start_frame) as im:
        sw, sh = im.size
    scale = min(1.0, 1920.0 / max(sw, sh)) if max(sw, sh) > 1920 else max(1.0, 1080.0 / max(sw, sh))
    out_w = max(320, (int(round(sw * scale)) // 2) * 2)
    out_h = max(320, (int(round(sh * scale)) // 2) * 2)
    seg_dur = duration * 0.7
    fade_dur = duration * 0.4
    offset = max(0.2, seg_dur - fade_dur)
    look_chain = ("," + ",".join(LOOK_FILTERS[look])) if look in LOOK_FILTERS and LOOK_FILTERS[look] else ""
    fc = (
        f"[0:v]scale={out_w}:{out_h}:force_original_aspect_ratio=increase,crop={out_w}:{out_h},fps={fps},format=yuv420p[v0];"
        f"[1:v]scale={out_w}:{out_h}:force_original_aspect_ratio=increase,crop={out_w}:{out_h},fps={fps},format=yuv420p[v1];"
        f"[v0][v1]xfade=transition=smoothleft:duration={fade_dur:.3f}:offset={offset:.3f}{look_chain},format=yuv420p[v]"
    )
    vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"] if codec == "h264" else [
        "-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"
    ]
    emit_progress(0.55, "Synthesizing Local Frame Bridge", f"Rendering {duration:.1f}s @ {fps}fps…")
    proc = subprocess.run(
        [FFMPEG, "-y", "-v", "error",
         "-loop", "1", "-t", f"{seg_dur:.3f}", "-i", str(start_frame),
         "-loop", "1", "-t", f"{seg_dur:.3f}", "-i", str(end_frame),
         "-filter_complex", fc, "-map", "[v]"] + vcodec + ["-movflags", "+faststart", str(output)],
        capture_output=True, text=True,
    )
    if proc.returncode != 0 or not output.exists():
        raise RuntimeError(f"Local bridge failed: {redact(proc.stderr.strip()[:300])}")
    return f"{FLEET_CFG['local'].get('short_label', 'Local')} Smooth Frame Bridge ({fps}fps)"


def apply_hires_video_finish(node_id: str, raw_video: Path, output: Path, cfg: dict[str, Any]) -> str:
    """Optional Auto 2x UltraSharp GPU Video Upscale finish chained after neural video gen."""
    emit_progress(0.86, "Auto 2× UltraSharp Finish", "Chaining neural super-resolution on generated clip…")
    hi_cfg = {
        "scale": 2,
        "model": "ultrasharp_4x",
        "preset": "video_restore",
        "tile_size": 512,
        "codec": str(cfg.get("codec", "hevc")),
        "record_library": False,
    }
    if node_id in NODE_SPECS:
        try:
            sr_eng = enhance_video_remote_gpu(node_id, raw_video, output, hi_cfg)
            return f" + 2× Finish ({sr_eng.split('·')[-1].strip()})"
        except Exception:
            pass
    # Local VideoToolbox 2x Lanczos+CAS fallback
    hi_cfg["node"] = "local"
    hi_cfg["sharpen"] = 0.4
    hi_args = argparse.Namespace(input=str(raw_video), output=str(output), config=json.dumps(hi_cfg))
    if cmd_enhance_video(hi_args) == 0 and output.exists():
        return " + Local 2× Finish"
    shutil.copy2(raw_video, output)
    return ""


def generate_video_neural_v2v_with_fallback(
    node_id: str,
    source_video: Path,
    output: Path,
    cfg: dict[str, Any],
    anchor_frame: Path | None = None,
) -> tuple[str, int]:
    """Runs Neural V2V preferring LTX-Video and retries alternate video models on failure."""
    try:
        return generate_video_neural_v2v(node_id, source_video, output, cfg, anchor_frame=anchor_frame)
    except Exception as first_exc:
        probe = probe_remote_node(node_id)
        vmodels = list(probe.get("gen_video_models") or [])
        primary = pick_gen_video_model(vmodels, str(cfg.get("video_model", "auto")), prefer_v2v=True)
        alternates = [m for m in vmodels if m != primary and "ti2v-5b" not in m.lower()]
        if alternates:
            alt_cfg = dict(cfg)
            alt_cfg["video_model"] = alternates[0]
            emit_progress(0.28, "Retrying V2V with Alternate Model", f"Switching to {Path(alternates[0].replace(chr(92), '/')).name}…")
            try:
                return generate_video_neural_v2v(node_id, source_video, output, alt_cfg, anchor_frame=anchor_frame)
            except Exception as second_exc:
                raise RuntimeError(f"{first_exc} | Alternate V2V failed: {second_exc}") from second_exc
        raise


def generate_video_cinematic_motion(source_frame: Path, output: Path, cfg: dict[str, Any]) -> str:
    if not FFMPEG:
        raise RuntimeError("ffmpeg is required for local video synthesis.")
    from PIL import Image

    motion = str(cfg.get("motion", "zoom_in"))
    duration = max(2.0, min(12.0, float(cfg.get("duration", 4.0))))
    fps = max(24, min(60, int(cfg.get("fps", 30))))
    codec = str(cfg.get("codec", "hevc"))
    look = str(cfg.get("look", "none"))
    total_frames = int(round(duration * fps))

    with Image.open(source_frame) as im:
        sw, sh = im.size
    scale = min(1.0, 1920.0 / max(sw, sh)) if max(sw, sh) > 1920 else max(1.0, 1080.0 / max(sw, sh))
    out_w = max(320, (int(round(sw * scale)) // 2) * 2)
    out_h = max(320, (int(round(sh * scale)) // 2) * 2)
    overscan_w = out_w * 2
    overscan_h = out_h * 2

    p = f"(on/{max(total_frames - 1, 1)})"
    if motion == "zoom_out":
        z_expr, x_expr, y_expr = f"1.22-0.22*{p}", "iw/2-(iw/zoom/2)", "ih/2-(ih/zoom/2)"
    elif motion == "pan_left":
        z_expr, x_expr, y_expr = "1.18", f"(iw-iw/zoom)*(1-{p})", "ih/2-(ih/zoom/2)"
    elif motion == "pan_right":
        z_expr, x_expr, y_expr = "1.18", f"(iw-iw/zoom)*{p}", "ih/2-(ih/zoom/2)"
    elif motion == "orbit":
        z_expr = f"1.14+0.06*sin(PI*{p})"
        x_expr = f"iw/2-(iw/zoom/2)+((iw-iw/zoom)*0.35)*sin(2*PI*{p})"
        y_expr = f"ih/2-(ih/zoom/2)+((ih-ih/zoom)*0.25)*cos(2*PI*{p})"
    elif motion == "subtle_breathe":
        z_expr, x_expr, y_expr = f"1.04+0.04*sin(PI*{p})", "iw/2-(iw/zoom/2)", "ih/2-(ih/zoom/2)"
    else:
        z_expr, x_expr, y_expr = f"1.0+0.20*{p}", "iw/2-(iw/zoom/2)", "ih/2-(ih/zoom/2)"

    vf_parts = [
        f"scale={overscan_w}:{overscan_h}:flags=lanczos",
        f"zoompan=z='{z_expr}':x='{x_expr}':y='{y_expr}':d={total_frames}:s={out_w}x{out_h}:fps={fps}",
    ]
    if look in LOOK_FILTERS and LOOK_FILTERS[look]:
        vf_parts.extend(LOOK_FILTERS[look])
    vf_parts.append("format=yuv420p")

    if codec == "h264":
        vcodec = ["-c:v", "h264_videotoolbox", "-q:v", "72", "-pix_fmt", "yuv420p"]
    else:
        vcodec = ["-c:v", "hevc_videotoolbox", "-q:v", "72", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"]

    emit_progress(0.55, "Synthesizing Motion Video", f"Rendering {duration:.1f}s @ {fps}fps ({motion.replace('_', ' ')})…")
    cmd = [
        FFMPEG, "-y", "-v", "error",
        "-loop", "1", "-i", str(source_frame),
        "-vf", ",".join(vf_parts),
        "-t", f"{duration:.3f}",
    ] + vcodec + ["-movflags", "+faststart", str(output)]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not output.exists():
        raise RuntimeError(f"Motion synthesis failed: {redact(proc.stderr.strip()[:400])}")
    return f"{FLEET_CFG['local'].get('short_label', 'Local')} Motion Synthesis ({motion}, {fps}fps)"


def cmd_generate_video(args: argparse.Namespace) -> int:
    t0 = time.monotonic()
    source = Path(args.input).expanduser().resolve()
    output = Path(args.output).expanduser().resolve()
    cfg = json.loads(args.config) if args.config else {}
    output.parent.mkdir(parents=True, exist_ok=True)

    mode = str(cfg.get("mode", "auto"))
    requested_node = str(cfg.get("node", "auto"))
    prompt = str(cfg.get("prompt", "")).strip()
    subject_trigger = str(cfg.get("subject_trigger", "")).strip()
    subject_class = str(cfg.get("subject_class", "person")).strip()
    if subject_trigger and subject_trigger not in prompt:
        prompt = f"{subject_trigger} {subject_class}, {prompt}" if prompt else f"{subject_trigger} {subject_class}, natural motion"
        cfg["prompt"] = prompt
    seed = int(cfg.get("seed", -1))
    hires_finish = bool(cfg.get("hires_finish", False))
    end_frame_raw = str(cfg.get("end_frame", "")).strip()
    end_frame_path = Path(end_frame_raw).expanduser().resolve() if end_frame_raw else None
    spot = cfg.get("spot_region") if isinstance(cfg.get("spot_region"), dict) else None

    # Localized video spot-region & timeframe edit (works on any video clip!)
    if spot and float(spot.get("w", 0)) >= 0.04 and float(spot.get("h", 0)) >= 0.04 and source.suffix.lower() in VIDEO_EXTS and mode not in ("stitch_bridge", "multi_context_gen"):
        try:
            engine = apply_spot_video_correction(source, output, spot, cfg)
            elapsed = int((time.monotonic() - t0) * 1000)
            if bool(cfg.get("record_library", True)):
                w, h = media_dimensions(output)
                record_library_entry({
                    "id": str(uuid.uuid4()),
                    "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    "kind": "gen_video",
                    "output_path": str(output),
                    "source_path": str(source),
                    "engine": engine,
                    "node": requested_node,
                    "preset": "spot_region",
                    "scale": 1,
                    "prompt": str(spot.get("prompt", "")).strip() or prompt,
                    "seed": 0,
                    "width": w,
                    "height": h,
                    "elapsed_ms": elapsed,
                })
            emit_progress(1.0, "Complete", engine)
            emit({"type": "result", "ok": True, "output": str(output), "node": requested_node, "engine": engine, "seed": 0, "elapsed_ms": elapsed})
            return 0
        except Exception as exc:
            emit({"type": "error", "message": redact(str(exc))})
            return 1

    with tempfile.TemporaryDirectory(prefix="barista-gvid-") as td:
        tmpdir = Path(td)
        frame_src, is_video_source = extract_frame_if_video(source, float(cfg.get("preview_time", 0.0)), tmpdir)
        end_frame_img: Path | None = None
        if end_frame_path and end_frame_path.exists():
            end_dir = tmpdir / "end_extract"
            end_dir.mkdir(exist_ok=True)
            end_frame_img, _ = extract_frame_if_video(end_frame_path, 0.0, end_dir)

        # Dedicated Video-to-Video Grade & Speed pipeline (local VideoToolbox)
        if mode == "v2v_restyle" and is_video_source:
            v2v_cfg = dict(cfg)
            v2v_cfg.setdefault("scale", 1)
            v2v_cfg.setdefault("node", "local")
            v2v_args = argparse.Namespace(input=str(source), output=str(output), config=json.dumps(v2v_cfg))
            return cmd_enhance_video(v2v_args)

        # 2-Stage Subject -> Keyframe -> Video: synthesize a sharp, identity-locked start keyframe first.
        # When a trained LoRA is attached and we're animating from scratch (auto / neural_i2v),
        # run Stage 1 as pure Text-to-Image (source=None) so the subject can take a 100% new dynamic
        # pose, outfit, and camera angle instead of being locked to the anchor photo's pose!
        if bool(cfg.get("two_stage_keyframe", False)) and mode not in ("stitch_bridge", "v2v_restyle", "extend_clip", "neural_v2v"):
            kf_node = resolve_compute_node(requested_node, cfg, require_diffusers=True)
            if kf_node in NODE_SPECS:
                try:
                    has_trained_lora = bool(str(cfg.get("lora_path", "")).strip())
                    emit_progress(
                        0.08,
                        "Stage 1: Subject Keyframe",
                        "Generating brand-new LoRA pose & scene…" if has_trained_lora else "Generating identity-locked start keyframe…",
                    )
                    kf_out = tmpdir / "stage1_keyframe.png"
                    kf_cfg = dict(cfg)
                    kf_cfg["strength"] = min(0.72, max(0.45, float(cfg.get("keyframe_strength", 0.58))))
                    kf_cfg["hires_scale"] = 1
                    kf_cfg["record_library"] = False
                    kf_source = None if (has_trained_lora and mode in ("auto", "neural_i2v")) else frame_src
                    generate_image_remote_gpu(kf_node, kf_source, kf_out, kf_cfg)
                    if kf_out.exists():
                        if bool(cfg.get("identity_detail_pass", True)):
                            emit_progress(0.14, "Stage 1b: Face Detail Pass", "Sharpening Stage-1 subject face before video animation…")
                            run_face_detail_pass(kf_node, kf_out, kf_cfg)
                        frame_src = kf_out
                except Exception as _kfe:
                    emit_progress(0.12, "Stage 1 Fallback", f"Using original start frame ({redact(str(_kfe))})")

        stage_out = (tmpdir / "raw_gen.mp4") if hires_finish else output
        engine = ""
        used_node = "local"
        cand_nodes = [requested_node] if requested_node in NODE_SPECS else list(NODE_SPECS.keys())

        # 0. Multi-Clip Stitch + Neural In-Between Generation
        if mode == "stitch_bridge":
            raw_inputs = cfg.get("inputs") or []
            seq_paths: list[Path] = []
            for p_str in raw_inputs:
                cand_p = Path(str(p_str)).expanduser().resolve()
                if cand_p.exists() and cand_p not in seq_paths:
                    seq_paths.append(cand_p)
            if not seq_paths and source.exists():
                seq_paths.append(source)
            if end_frame_path and end_frame_path.exists() and end_frame_path not in seq_paths:
                seq_paths.append(end_frame_path)
            if len(seq_paths) < 2:
                emit({"type": "error", "message": "Multi-Clip Stitch requires at least 2 staged clips or images."})
                return 1

            bridge_style = str(cfg.get("bridge_style", "neural")).lower()
            bridge_dur = max(1.5, min(4.5, float(cfg.get("bridge_duration", 2.5))))
            preserve_audio = bool(cfg.get("preserve_audio", True))
            codec = str(cfg.get("codec", "hevc"))

            # Determine shared canvas from first video (or first image)
            ref_w, ref_h, ref_fps = 1280, 720, max(16, min(60, int(cfg.get("fps", 24))))
            for sp in seq_paths:
                if sp.suffix.lower() in VIDEO_EXTS:
                    m = probe_video_meta(sp)
                    if m.get("width") and m.get("height"):
                        ref_w = max(320, (int(m["width"]) // 2) * 2)
                        ref_h = max(240, (int(m["height"]) // 2) * 2)
                        ref_fps = max(16, min(60, int(round(m.get("fps") or ref_fps))))
                        break
            else:
                mw, mh = media_dimensions(seq_paths[0])
                if mw and mh:
                    ref_w = max(320, (mw // 2) * 2)
                    ref_h = max(240, (mh // 2) * 2)

            # Convert any image items in the sequence into short normalized clips; honor optional per-clip trim
            clip_meta = cfg.get("clip_meta") if isinstance(cfg.get("clip_meta"), dict) else {}
            norm_clips: list[Path] = []
            for idx, sp in enumerate(seq_paths):
                meta_i = clip_meta.get(str(sp)) if isinstance(clip_meta.get(str(sp)), dict) else {}
                if sp.suffix.lower() in VIDEO_EXTS:
                    t_start = meta_i.get("trimStart")
                    t_end = meta_i.get("trimEnd")
                    if (t_start is not None and float(t_start) > 0.0) or (t_end is not None and float(t_end) > 0.1):
                        trimmed = tmpdir / f"trimmed_{idx}.mp4"
                        tcmd = [FFMPEG, "-y", "-v", "error"]
                        if t_start is not None and float(t_start) > 0:
                            tcmd += ["-ss", f"{float(t_start):.3f}"]
                        tcmd += ["-i", str(sp)]
                        if t_end is not None and float(t_end) > (float(t_start or 0) + 0.1):
                            tcmd += ["-t", f"{float(t_end) - float(t_start or 0):.3f}"]
                        vcodec_t = ["-c:v", "h264_videotoolbox", "-q:v", "74", "-pix_fmt", "yuv420p"] if codec == "h264" else [
                            "-c:v", "hevc_videotoolbox", "-q:v", "74", "-tag:v", "hvc1", "-pix_fmt", "yuv420p"
                        ]
                        tcmd += vcodec_t + ["-c:a", "aac", "-movflags", "+faststart", str(trimmed)]
                        p_tr = subprocess.run(tcmd, capture_output=True, text=True)
                        norm_clips.append(trimmed if (p_tr.returncode == 0 and trimmed.exists()) else sp)
                    else:
                        norm_clips.append(sp)
                else:
                    still_clip = tmpdir / f"still_{idx}.mp4"
                    image_to_still_clip(sp, still_clip, duration=min(3.0, max(1.5, bridge_dur)), fps=ref_fps, w=ref_w, h=ref_h, codec=codec)
                    norm_clips.append(still_clip)

            if bridge_style == "neural":
                # Pick neural video GPU node once if reachable
                neural_node = None
                if requested_node != "local":
                    for cand in cand_nodes:
                        p = probe_remote_node(cand)
                        if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                            neural_node = cand
                            used_node = cand
                            break

                timeline: list[Path] = [norm_clips[0]]
                bridge_eng_note = ""
                total_bridges = len(norm_clips) - 1
                bridge_cfg = dict(cfg)
                bridge_cfg["duration"] = bridge_dur
                bridge_cfg["fps"] = min(24, ref_fps) if neural_node else ref_fps

                for i in range(total_bridges):
                    pct = 0.12 + 0.68 * (i / max(total_bridges, 1))
                    emit_progress(
                        pct,
                        f"Generating In-Between Bridge {i + 1}/{total_bridges}",
                        f"{seq_paths[i].name} → {seq_paths[i + 1].name}",
                    )
                    b_dir = tmpdir / f"bridge_{i}"
                    b_dir.mkdir(exist_ok=True)
                    start_f = extract_last_frame(norm_clips[i], b_dir)
                    end_f = extract_first_frame(norm_clips[i + 1], b_dir, stem=f"next_{i}")
                    bridge_mp4 = b_dir / f"bridge_{i}.mp4"
                    pair_cfg = dict(bridge_cfg)
                    meta_i = clip_meta.get(str(seq_paths[i])) if isinstance(clip_meta.get(str(seq_paths[i])), dict) else {}
                    gap_prompt = str(meta_i.get("bridgePrompt", "")).strip()
                    if gap_prompt:
                        pair_cfg["prompt"] = gap_prompt
                    if neural_node:
                        try:
                            b_eng, b_seed = generate_video_neural_i2v_with_fallback(neural_node, start_f, bridge_mp4, pair_cfg, end_frame=end_f)
                            bridge_eng_note = b_eng
                            if seed < 0:
                                seed = b_seed
                        except Exception as exc:
                            emit({"type": "error", "message": f"AI In-Between Bridge {i + 1} failed on GPU: {redact(str(exc))}"})
                            return 1
                    else:
                        bridge_eng_note = generate_video_local_bridge(start_f, end_f, bridge_mp4, pair_cfg)
                    timeline.append(bridge_mp4)
                    timeline.append(norm_clips[i + 1])

                emit_progress(0.84, "Stitching Multi-Clip Timeline", f"Joining {len(norm_clips)} clips + {total_bridges} AI bridges…")
                concat_video_sequence(timeline, stage_out, codec=codec, preserve_audio=preserve_audio, xfade_sec=0.0)
                engine = f"Multi-Clip Stitch ({len(norm_clips)} clips + {total_bridges} bridges · {bridge_eng_note})"
            elif bridge_style == "xfade":
                emit_progress(0.55, "Crossfade Stitching Clips", f"Blending {len(norm_clips)} clips seamlessly…")
                concat_video_sequence(
                    norm_clips, stage_out, codec=codec, preserve_audio=preserve_audio,
                    xfade_sec=min(1.2, max(0.4, bridge_dur * 0.4)),
                )
                engine = f"{FLEET_CFG['local'].get('short_label', 'Local')} Multi-Clip Crossfade Stitch ({len(norm_clips)} clips)"
            else:
                emit_progress(0.55, "Stitching Clips", f"Joining {len(norm_clips)} clips cleanly…")
                concat_video_sequence(norm_clips, stage_out, codec=codec, preserve_audio=preserve_audio, xfade_sec=0.0)
                engine = f"{FLEET_CFG['local'].get('short_label', 'Local')} Multi-Clip Seamless Stitch ({len(norm_clips)} clips)"

        # 0b. Multi-Video Context Synthesis (Unique Generation Driven by Multiple Source Clips/Images)
        elif mode == "multi_context_gen":
            raw_inputs = cfg.get("inputs") or []
            ctx_paths: list[Path] = []
            for p_str in raw_inputs:
                cand_p = Path(str(p_str)).expanduser().resolve()
                if cand_p.exists() and cand_p not in ctx_paths:
                    ctx_paths.append(cand_p)
            if not ctx_paths and source.exists():
                ctx_paths.append(source)
            if len(ctx_paths) < 2 and end_frame_path and end_frame_path.exists() and end_frame_path not in ctx_paths:
                ctx_paths.append(end_frame_path)

            strategy = str(cfg.get("context_strategy", "fusion_synthesis")).lower()
            codec = str(cfg.get("codec", "hevc"))
            hero_frames: list[Path] = []
            for idx, cp in enumerate(ctx_paths[:8]):
                hdir = tmpdir / f"ctx_{idx}"
                hdir.mkdir(exist_ok=True)
                hero_frames.append(extract_hero_frame(cp, hdir, stem=f"src_{idx}"))

            emit_progress(0.14, "Extracting Multi-Source Visual DNA", f"Analyzing {len(hero_frames)} source clips/frames…")
            collage_path, fused_seed, dna_summary = build_context_collage_and_dna(hero_frames, tmpdir)

            # Optional local Vision AI motif fusion across the contact sheet
            vlm_fusion, _ = query_local_vlm(
                collage_path,
                instruction=(
                    "You are looking at a grid of multiple reference clips/images. "
                    "Write ONE concise cinematic video prompt (under 35 words) that creatively fuses "
                    "their shared visual motifs, lighting, color palette, and subjects into a unique new scene."
                ),
            )
            fused_prompt = prompt
            if vlm_fusion:
                fused_prompt = f"{prompt}. {vlm_fusion}" if prompt else vlm_fusion
            elif not fused_prompt:
                fused_prompt = f"unique cinematic synthesis blending all reference scenes, {dna_summary}, smooth atmospheric motion"
            elif dna_summary not in fused_prompt:
                fused_prompt = f"{fused_prompt}, {dna_summary}"

            ctx_cfg = dict(cfg)
            ctx_cfg["prompt"] = fused_prompt

            if strategy == "story_montage" and len(hero_frames) >= 2:
                neural_node = None
                if requested_node != "local":
                    for cand in cand_nodes:
                        p = probe_remote_node(cand)
                        if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                            neural_node = cand
                            used_node = cand
                            break
                legs: list[Path] = []
                leg_eng = ""
                leg_cfg = dict(ctx_cfg)
                leg_cfg["duration"] = max(2.0, min(4.0, float(cfg.get("bridge_duration", 2.5))))
                for i in range(len(hero_frames) - 1):
                    emit_progress(
                        0.20 + 0.62 * (i / max(len(hero_frames) - 1, 1)),
                        f"Morphing Context {i + 1} → {i + 2}",
                        f"{ctx_paths[i].name} → {ctx_paths[i + 1].name}",
                    )
                    leg_out = tmpdir / f"story_leg_{i}.mp4"
                    if neural_node:
                        try:
                            leg_eng, l_seed = generate_video_neural_i2v_with_fallback(neural_node, hero_frames[i], leg_out, leg_cfg, end_frame=hero_frames[i + 1])
                            if seed < 0:
                                seed = l_seed
                        except Exception as exc:
                            emit({"type": "error", "message": f"Morph Chain leg {i + 1} failed on GPU: {redact(str(exc))}"})
                            return 1
                    else:
                        leg_eng = generate_video_local_bridge(hero_frames[i], hero_frames[i + 1], leg_out, leg_cfg)
                    legs.append(leg_out)
                emit_progress(0.86, "Assembling Continuous Morph Story", f"Joining {len(legs)} neural morph segments…")
                concat_video_sequence(legs, stage_out, codec=codec, preserve_audio=False, xfade_sec=0.0)
                engine = f"Multi-Context Story Morph ({len(hero_frames)} sources · {leg_eng})"

            elif strategy == "motion_style_transfer":
                motion_vid = next((p for p in ctx_paths if p.suffix.lower() in VIDEO_EXTS), None)
                if motion_vid is None:
                    emit({"type": "error", "message": "Motion + Style requires at least 1 video clip staged (for motion) alongside your style/subject image(s). Switch to Fusion Scene or Morph Chain for image-only inputs."})
                    return 1
                # If a trained Subject LoRA is attached, restyle Frame 1 of the motion clip first so
                # LTXConditionPipeline transfers the actual subject identity onto Clip #1's choreography!
                anchor_f1: Path | None = None
                if str(ctx_cfg.get("lora_path", "")).strip() and requested_node != "local":
                    img_node = resolve_compute_node(requested_node, ctx_cfg, require_diffusers=True)
                    if img_node in NODE_SPECS:
                        try:
                            emit_progress(0.18, "Restyling Frame 1 with Subject LoRA", "Locking subject identity onto Motion Clip Frame 1…")
                            raw_f1 = extract_first_frame(motion_vid, tmpdir, stem="motion_f1")
                            styled_f1 = tmpdir / "motion_f1_lora.png"
                            f1_cfg = dict(ctx_cfg)
                            f1_cfg["strength"] = max(0.55, min(0.78, float(cfg.get("strength", 0.65))))
                            f1_cfg["hires_scale"] = 1
                            f1_cfg["record_library"] = False
                            generate_image_remote_gpu(img_node, raw_f1, styled_f1, f1_cfg)
                            if styled_f1.exists():
                                if bool(cfg.get("identity_detail_pass", True)):
                                    run_face_detail_pass(img_node, styled_f1, f1_cfg)
                                anchor_f1 = styled_f1
                        except Exception:
                            anchor_f1 = None
                # Motion video supplies base choreography; remaining inputs supply color DNA + VLM motifs (+ LoRA Frame 1)
                if requested_node != "local":
                    for cand in cand_nodes:
                        p = probe_remote_node(cand)
                        if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                            try:
                                v2v_cfg = dict(ctx_cfg)
                                if "ti2v" in str(v2v_cfg.get("video_model", "")).lower():
                                    v2v_cfg["video_model"] = "auto"
                                engine, seed = generate_video_neural_v2v_with_fallback(cand, motion_vid, stage_out, v2v_cfg, anchor_frame=anchor_f1)
                                used_node = cand
                                f1_tag = " + LoRA Frame-1 Lock" if anchor_f1 is not None else ""
                                engine = f"Multi-Context Motion+Style ({len(ctx_paths)} inputs{f1_tag} · {engine})"
                                break
                            except Exception as exc:
                                emit({"type": "error", "message": f"Motion + Style neural V2V failed on GPU: {redact(str(exc))}"})
                                return 1
                if not engine:
                    emit({"type": "error", "message": "No reachable GPU node with LTX-Video / Neural V2V is available for Motion + Style."})
                    return 1

            else:
                # Default: Fusion Synthesis (Stage 1: GPU Img2Img unique composite keyframe -> Stage 2: Neural I2V)
                synth_keyframe = fused_seed
                stage1_note = ""
                if requested_node != "local":
                    img_node = resolve_compute_node(requested_node, ctx_cfg, require_diffusers=True)
                    if img_node in NODE_SPECS:
                        try:
                            emit_progress(0.26, "Synthesizing Fused Context Keyframe", f"Blending {len(hero_frames)} sources on {NODE_SPECS[img_node]['label']}…")
                            img_cfg = dict(ctx_cfg)
                            img_cfg["strength"] = max(0.42, min(0.78, float(cfg.get("strength", 0.62))))
                            img_cfg["steps"] = max(4, min(24, int(cfg.get("steps", 8))))
                            img_cfg["hires_scale"] = 1
                            fused_img_out = tmpdir / "fused_diffusion_keyframe.png"
                            img_eng, img_seed = generate_image_remote_gpu(img_node, fused_seed, fused_img_out, img_cfg)
                            if fused_img_out.exists():
                                synth_keyframe = fused_img_out
                                stage1_note = f"{img_eng} → "
                                used_node = img_node
                                if seed < 0:
                                    seed = img_seed
                        except Exception:
                            pass

                if requested_node != "local":
                    for cand in cand_nodes:
                        p = probe_remote_node(cand)
                        if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                            try:
                                v_eng, v_seed = generate_video_neural_i2v_with_fallback(cand, synth_keyframe, stage_out, ctx_cfg)
                                used_node = cand
                                if seed < 0:
                                    seed = v_seed
                                engine = f"Multi-Context Fusion ({len(ctx_paths)} sources · {stage1_note}{v_eng})"
                                break
                            except Exception as exc:
                                emit({"type": "error", "message": f"Multi-Context Fusion video failed on GPU: {redact(str(exc))}"})
                                return 1
                if not engine:
                    m_eng = generate_video_cinematic_motion(synth_keyframe, stage_out, ctx_cfg)
                    engine = f"Multi-Context Fusion ({len(ctx_paths)} sources · {stage1_note}{m_eng})"

        # 1. True Neural Video-to-Video (WanVideoToVideoPipeline / LTXConditionPipeline)
        elif mode == "neural_v2v":
            if not is_video_source:
                emit({"type": "error", "message": "Neural Video-to-Video requires a video input file."})
                return 1
            for cand in cand_nodes:
                p = probe_remote_node(cand)
                if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                    try:
                        engine, seed = generate_video_neural_v2v_with_fallback(cand, source, stage_out, cfg)
                        used_node = cand
                        break
                    except Exception as exc:
                        emit({"type": "error", "message": redact(str(exc))})
                        return 1
            if not engine:
                emit({"type": "error", "message": "No GPU node with a neural video model (LTX-Video or Wan 2.2) is ready yet."})
                return 1

        # 2. First + Last Frame Generative Bridge
        elif mode == "first_last_bridge":
            if not end_frame_img or not end_frame_img.exists():
                emit({"type": "error", "message": "First → Last Frame Bridge requires choosing an End Frame image."})
                return 1
            if requested_node != "local":
                for cand in cand_nodes:
                    p = probe_remote_node(cand)
                    if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                        try:
                            engine, seed = generate_video_neural_i2v_with_fallback(cand, frame_src, stage_out, cfg, end_frame=end_frame_img)
                            used_node = cand
                            break
                        except Exception as exc:
                            emit({"type": "error", "message": redact(str(exc))})
                            return 1
            if not engine:
                engine = generate_video_local_bridge(frame_src, end_frame_img, stage_out, cfg)

        # 3. One-Click Clip Extension (extract last frame -> generate continuation -> seamless concat)
        elif mode == "extend_clip":
            if not is_video_source:
                emit({"type": "error", "message": "Extend Clip requires an existing video file."})
                return 1
            last_frame = extract_last_frame(source, tmpdir)
            ext_clip = tmpdir / "extension.mp4"
            ext_cfg = dict(cfg)
            src_meta = probe_video_meta(source)
            if src_meta.get("fps"):
                ext_cfg["fps"] = max(16, min(24, int(round(src_meta["fps"]))))
            if not str(ext_cfg.get("prompt", "")).strip():
                ext_cfg["prompt"] = "seamless natural continuation of the scene, continuing fluid motion and lighting"
            if requested_node != "local":
                for cand in cand_nodes:
                    p = probe_remote_node(cand)
                    if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                        try:
                            engine, seed = generate_video_neural_i2v_with_fallback(cand, last_frame, ext_clip, ext_cfg)
                            used_node = cand
                            break
                        except Exception as exc:
                            emit({"type": "error", "message": redact(str(exc))})
                            return 1
            if not engine:
                engine = generate_video_cinematic_motion(last_frame, ext_clip, ext_cfg)
            emit_progress(0.86, "Concatenating Extended Clip", "Joining original video with generated continuation…")
            concat_videos_seamless(source, ext_clip, stage_out, codec=str(cfg.get("codec", "hevc")))
            engine = f"Extended · {engine}"

        # 4. Auto / Neural I2V / Hybrid GPU Restyle + Motion / Local Motion
        else:
            if mode in ("auto", "neural_i2v") and requested_node != "local":
                for cand in cand_nodes:
                    p = probe_remote_node(cand)
                    if p.get("reachable") and p.get("python_diffusers") and p.get("gen_video_models"):
                        try:
                            engine, seed = generate_video_neural_i2v_with_fallback(cand, frame_src, stage_out, cfg)
                            used_node = cand
                            break
                        except Exception as exc:
                            emit({"type": "error", "message": redact(str(exc))})
                            return 1

            if not engine:
                motion_input = frame_src
                restyle_note = ""
                if mode in ("auto", "hybrid_restyle_motion") and prompt and requested_node != "local":
                    cand = resolve_compute_node(requested_node, cfg, require_diffusers=True)
                    if cand in NODE_SPECS:
                        try:
                            restyled = tmpdir / "restyled_keyframe.png"
                            img_engine, seed = generate_image_remote_gpu(cand, frame_src, restyled, cfg)
                            motion_input = restyled
                            restyle_note = f"{img_engine} + "
                            used_node = cand
                        except Exception:
                            pass
                motion_engine = generate_video_cinematic_motion(motion_input, stage_out, cfg)
                engine = restyle_note + motion_engine

        # Optional Auto 2x UltraSharp Neural Video Finish
        if hires_finish and stage_out.exists():
            engine += apply_hires_video_finish(used_node, stage_out, output, cfg)
        elif stage_out != output and stage_out.exists():
            shutil.copy2(stage_out, output)

    elapsed = int((time.monotonic() - t0) * 1000)
    if seed < 0:
        seed = 0
    if bool(cfg.get("record_library", True)):
        w, h = media_dimensions(output)
        record_library_entry({
            "id": str(uuid.uuid4()),
            "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "kind": "gen_video",
            "output_path": str(output),
            "source_path": str(source),
            "engine": engine,
            "node": used_node,
            "preset": f"{mode}/{cfg.get('motion', 'zoom_in')}",
            "scale": 1,
            "prompt": prompt,
            "seed": seed,
            "width": w,
            "height": h,
            "elapsed_ms": elapsed,
        })

    emit_progress(1.0, "Complete", engine)
    emit({
        "type": "result",
        "ok": True,
        "output": str(output),
        "node": used_node,
        "engine": engine,
        "seed": seed,
        "elapsed_ms": elapsed,
    })
    return 0


def cmd_setup_node(args: argparse.Namespace) -> int:
    node_id = args.node
    if node_id not in NODE_SPECS:
        emit({"type": "error", "message": f"Unknown GPU node '{node_id}'. Configure it in ~/.config/barista/ai_fleet.json."})
        return 1
    spec = NODE_SPECS[node_id]
    emit_progress(0.1, f"Probing {spec['label']}", "Checking CUDA Python environment…")
    probe = probe_remote_node(node_id)
    if not probe.get("reachable"):
        emit({"type": "error", "message": f"{spec['label']} is not reachable via SSH."})
        return 1
    py_exe = probe.get("python_spandrel") or probe.get("python")
    if not py_exe:
        emit({"type": "error", "message": f"No CUDA PyTorch Python found on {spec['label']}."})
        return 1

    if not probe.get("spandrel"):
        emit_progress(0.25, f"Installing Spandrel on {spec['label']}", "Adding spandrel + pillow…")
        rc, out, err = run_powershell(
            spec["ssh"],
            f"& '{py_exe}' -m pip install --quiet --no-deps spandrel; & '{py_exe}' -m pip install --quiet spandrel pillow einops",
            timeout=240,
        )
        if rc != 0:
            emit({"type": "error", "message": f"Failed to install spandrel: {redact((err or out).strip()[:300])}"})
            return 1

    model_dir = spec["model_dirs"][0] if spec["model_dirs"] else r"C:\models\upscale"
    run_powershell(spec["ssh"], f"New-Item -ItemType Directory -Force -Path '{model_dir}' | Out-Null", timeout=15)

    items = list(MODEL_CATALOG.items())
    for idx, (_, meta) in enumerate(items):
        pct = 0.4 + 0.55 * (idx / max(len(items), 1))
        fname = meta["filename"]
        url = meta["url"]
        emit_progress(pct, f"Downloading {fname}", f"Caching open weights into {model_dir} on {spec['label']}…")
        dl_ps = (
            f"$dest = Join-Path '{model_dir}' '{fname}'; "
            f"if (-not (Test-Path $dest) -or (Get-Item $dest).Length -lt 1000000) {{ "
            f"Invoke-WebRequest -Uri '{url}' -OutFile $dest -UseBasicParsing }}"
        )
        rc, _, err = run_powershell(spec["ssh"], dl_ps, timeout=300)
        if rc != 0:
            emit({"type": "error", "message": f"Download of {fname} failed: {redact(err.strip()[:250])}"})
            return 1

    emit_progress(1.0, "Ready", f"{spec['label']} neural upscalers installed")
    updated = probe_remote_node(node_id)
    emit({"type": "result", "ok": True, "node": updated})
    return 0


def cmd_setup_gen_models(args: argparse.Namespace) -> int:
    node_id = args.node
    pack = args.pack
    if node_id not in NODE_SPECS:
        emit({"type": "error", "message": f"Unknown GPU node '{node_id}'. Configure it in ~/.config/barista/ai_fleet.json."})
        return 1
    spec = NODE_SPECS[node_id]
    probe = probe_remote_node(node_id)
    if not probe.get("reachable"):
        emit({"type": "error", "message": f"{spec['label']} is unreachable."})
        return 1
    py_exe = probe.get("python_diffusers") or probe.get("python")
    if not py_exe:
        emit({"type": "error", "message": f"No CUDA Python found on {spec['label']}."})
        return 1

    if not probe.get("diffusers"):
        emit_progress(0.2, f"Installing Diffusers on {spec['label']}", "Installing diffusers, accelerate, imageio-ffmpeg, ftfy…")
        rc, out, err = run_powershell(
            spec["ssh"],
            f"& '{py_exe}' -m pip install --quiet diffusers accelerate transformers safetensors huggingface_hub imageio imageio-ffmpeg ftfy sentencepiece",
            timeout=300,
        )
        if rc != 0:
            emit({"type": "error", "message": f"Install failed: {redact((err or out).strip()[:300])}"})
            return 1
    else:
        # Ensure video export & Wan tokenizer deps exist on already-configured diffusers boxes.
        run_powershell(
            spec["ssh"],
            f"& '{py_exe}' -m pip install --quiet imageio imageio-ffmpeg ftfy",
            timeout=120,
        )

    if pack in GEN_MODEL_CATALOG:
        meta = GEN_MODEL_CATALOG[pack]
        base_dirs = spec["gen_video_dirs"] if meta["kind"] == "video" else spec["gen_image_dirs"]
        base_dir = base_dirs[0] if base_dirs else (r"C:\models\video_gen" if meta["kind"] == "video" else r"C:\models\hf")
        target_dir = base_dir.rstrip("\\/") + "\\" + meta["folder_name"]
        emit_progress(0.45, f"Downloading {meta['title']}", f"Caching {meta['repo']} into {target_dir} on {spec['label']}…")
        ignore = meta.get("ignore_patterns") or ["*.bin", "*.onnx", "*.onnx_data", "flax_*", "tf_*"]
        dl_py = (
            "from huggingface_hub import snapshot_download; "
            f"snapshot_download(repo_id={meta['repo']!r}, local_dir={target_dir!r}, "
            f"ignore_patterns={ignore!r})"
        )
        rc, out, err = run_powershell(spec["ssh"], f"& '{py_exe}' -c \"{dl_py}\"", timeout=1800, retries=1)
        if rc != 0:
            emit({"type": "error", "message": f"Model download failed: {redact((err or out).strip()[:300])}"})
            return 1

    emit_progress(1.0, "Ready", f"Generative models ready on {spec['label']}")
    emit({"type": "result", "ok": True, "node": probe_remote_node(node_id)})
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Barista Suite AI Enhancement & Generative Engine")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("probe-nodes")
    sub.add_parser("list-library")

    p_an = sub.add_parser("analyze")
    p_an.add_argument("--input", required=True)
    p_an.add_argument("--timestamp", type=float, default=0.0)

    p_img = sub.add_parser("enhance-image")
    p_img.add_argument("--input", required=True)
    p_img.add_argument("--output", required=True)
    p_img.add_argument("--config", default="{}")

    p_vid = sub.add_parser("enhance-video")
    p_vid.add_argument("--input", required=True)
    p_vid.add_argument("--output", required=True)
    p_vid.add_argument("--config", default="{}")

    p_gimg = sub.add_parser("generate-image")
    p_gimg.add_argument("--input", required=False, default="")
    p_gimg.add_argument("--output", required=True)
    p_gimg.add_argument("--config", default="{}")

    p_gvid = sub.add_parser("generate-video")
    p_gvid.add_argument("--input", required=True)
    p_gvid.add_argument("--output", required=True)
    p_gvid.add_argument("--config", default="{}")

    p_setup = sub.add_parser("setup-node")
    p_setup.add_argument("--node", required=True)

    p_gsetup = sub.add_parser("setup-gen-models")
    p_gsetup.add_argument("--node", required=True)
    p_gsetup.add_argument(
        "--pack",
        default="deps",
        choices=["deps", "sdxl_base", "sdxl_turbo", "ltx_video", "wan22_ti2v_5b", "wan21_i2v_14b", "wan21_flf2v_14b"],
    )

    args = parser.parse_args()
    if args.command == "probe-nodes":
        return cmd_probe_nodes()
    if args.command == "list-library":
        return cmd_list_library()
    if args.command == "analyze":
        return cmd_analyze(args)
    if args.command == "enhance-image":
        return cmd_enhance_image(args)
    if args.command == "enhance-video":
        return cmd_enhance_video(args)
    if args.command == "generate-image":
        return cmd_generate_image(args)
    if args.command == "generate-video":
        return cmd_generate_video(args)
    if args.command == "setup-node":
        return cmd_setup_node(args)
    if args.command == "setup-gen-models":
        return cmd_setup_gen_models(args)
    return 2


if __name__ == "__main__":
    sys.exit(main())
