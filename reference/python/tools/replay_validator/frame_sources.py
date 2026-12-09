"""Frame sources for replay: a video file or a folder of recorded frames. Yield (frame_bgr, timestamp_s)."""

from __future__ import annotations

import math
import re
from pathlib import Path
from typing import Iterator

import cv2
import numpy as np

IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".bmp", ".tif", ".tiff", ".webp"}


def iter_video(path: str | Path, fps: float | None = None, max_frames: int | None = None) -> Iterator[tuple[np.ndarray, float]]:
    path = Path(path)
    if not path.is_file():
        raise FileNotFoundError(f"video not found: {path}")
    cap = cv2.VideoCapture(str(path))
    if not cap.isOpened():
        raise IOError(f"OpenCV could not open video: {path} (non-ASCII paths may fail on Windows)")
    try:
        src_fps = fps or cap.get(cv2.CAP_PROP_FPS)
        if not src_fps or not math.isfinite(src_fps) or src_fps <= 0:
            src_fps = 30.0
        index = 0
        while max_frames is None or index < max_frames:
            ok, frame = cap.read()
            if not ok or frame is None:
                break
            yield frame, index / src_fps
            index += 1
    finally:
        cap.release()


def _natural_key(p: Path) -> list:
    return [int(t) if t.isdigit() else t.lower() for t in re.split(r"(\d+)", p.name)]


def list_frame_files(directory: str | Path) -> list[Path]:
    directory = Path(directory)
    if not directory.is_dir():
        raise FileNotFoundError(f"frame directory not found: {directory}")
    files = [p for p in directory.iterdir() if p.is_file() and p.suffix.lower() in IMAGE_EXTENSIONS]
    if not files:
        raise FileNotFoundError(f"no image files in {directory}")
    return sorted(files, key=_natural_key)


def read_image(path: str | Path) -> np.ndarray:
    """cv2.imread replacement that works with non-ASCII (e.g. Hebrew) Windows paths."""
    data = np.fromfile(str(path), dtype=np.uint8)
    image = cv2.imdecode(data, cv2.IMREAD_COLOR)
    if image is None:
        raise IOError(f"could not decode image: {path}")
    return image


def write_image(path: str | Path, image: np.ndarray) -> None:
    path = Path(path)
    ok, buf = cv2.imencode(path.suffix or ".png", image)
    if not ok:
        raise IOError(f"could not encode image: {path}")
    buf.tofile(str(path))


def iter_frame_dir(directory: str | Path, fps: float = 30.0, max_frames: int | None = None) -> Iterator[tuple[np.ndarray, float]]:
    if fps <= 0:
        raise ValueError("fps must be > 0")
    for index, file in enumerate(list_frame_files(directory)):
        if max_frames is not None and index >= max_frames:
            break
        yield read_image(file), index / fps
