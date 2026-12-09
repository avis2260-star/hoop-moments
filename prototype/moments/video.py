"""Video access through ffmpeg: one timeline over several chapter files (GoPro GX01.., GX02..).

* `probe(paths)`            -> Timeline (size, fps, per-chapter offsets)
* `iter_frames(tl, fps, ..)` -> (frame_bgr, t) at a reduced analysis rate (GPU decode when available)
* `read_window(tl, t0, t1)`  -> full-rate frames for refining a moment
* `cut_clip(tl, t0, t1, out)` -> short MP4 around a moment
"""

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator

import numpy as np

FFMPEG = shutil.which("ffmpeg") or "ffmpeg"
FFPROBE = shutil.which("ffprobe") or "ffprobe"


@dataclass(frozen=True)
class Chapter:
    path: Path
    offset: float    # start on the global timeline (s)
    duration: float


@dataclass(frozen=True)
class Timeline:
    chapters: tuple[Chapter, ...]
    width: int
    height: int
    fps: float

    @property
    def duration(self) -> float:
        last = self.chapters[-1]
        return last.offset + last.duration

    def locate(self, t: float) -> tuple[Chapter, float]:
        """Chapter containing global time t and the local time inside it."""
        for ch in self.chapters:
            if t < ch.offset + ch.duration:
                return ch, max(0.0, t - ch.offset)
        last = self.chapters[-1]
        return last, last.duration

    def to_json(self) -> dict:
        return {"width": self.width, "height": self.height, "fps": self.fps,
                "chapters": [{"path": str(c.path), "offset": c.offset, "duration": c.duration} for c in self.chapters]}

    @classmethod
    def from_json(cls, d: dict) -> "Timeline":
        return cls(tuple(Chapter(Path(c["path"]), c["offset"], c["duration"]) for c in d["chapters"]),
                   d["width"], d["height"], d["fps"])


def _probe_one(path: Path) -> dict:
    out = subprocess.run(
        [FFPROBE, "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height,r_frame_rate:format=duration", "-of", "json", str(path)],
        capture_output=True, check=True,
    ).stdout
    return json.loads(out.decode("utf-8"))


def probe(paths: list[str | Path]) -> Timeline:
    chapters, offset, size, fps = [], 0.0, None, None
    for p in paths:
        p = Path(p)
        if not p.is_file():
            raise FileNotFoundError(p)
        info = _probe_one(p)
        st = info["streams"][0]
        num, den = st["r_frame_rate"].split("/")
        this_fps = float(num) / float(den)
        this_size = (int(st["width"]), int(st["height"]))
        if size is None:
            size, fps = this_size, this_fps
        elif this_size != size:
            raise ValueError(f"{p.name}: size {this_size} differs from {size}")
        dur = float(info["format"]["duration"])
        chapters.append(Chapter(p, offset, dur))
        offset += dur
    if not chapters:
        raise ValueError("no input videos")
    return Timeline(tuple(chapters), size[0], size[1], fps)


def _concat_list(tl: Timeline) -> Path:
    fd = tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8")
    with fd:
        for ch in tl.chapters:
            fd.write("file '" + str(ch.path).replace("'", "'\\''") + "'\n")
    return Path(fd.name)


def _hwaccel() -> list[str]:
    try:
        out = subprocess.run([FFMPEG, "-hide_banner", "-hwaccels"], capture_output=True, timeout=10).stdout.decode()
        return ["-hwaccel", "cuda"] if "cuda" in out.split() else []
    except (OSError, subprocess.SubprocessError):
        return []


def _raw_pipe(args: list[str], width: int, height: int) -> Iterator[np.ndarray]:
    proc = subprocess.Popen([FFMPEG, "-v", "error", *args, "-f", "rawvideo", "-pix_fmt", "bgr24", "-"],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=width * height * 3 * 4)
    size = width * height * 3
    try:
        while True:
            buf = proc.stdout.read(size)
            if len(buf) < size:
                break
            yield np.frombuffer(buf, np.uint8).reshape(height, width, 3)
    finally:
        proc.stdout.close()
        proc.kill()
        proc.wait()


def iter_frames(tl: Timeline, fps: float, start: float = 0.0, duration: float | None = None,
                width: int | None = None) -> Iterator[tuple[np.ndarray, float]]:
    """Frames on the global timeline at `fps`, optionally resized to `width` (aspect kept)."""
    out_w = width or tl.width
    out_h = int(round(tl.height * out_w / tl.width / 2)) * 2
    lst = _concat_list(tl)
    vf = f"fps={fps}" + (f",scale={out_w}:{out_h}" if out_w != tl.width else "")
    args = [*_hwaccel(), "-ss", f"{start:.3f}", "-f", "concat", "-safe", "0", "-i", str(lst)]
    if duration is not None:
        args += ["-t", f"{duration:.3f}"]
    args += ["-vf", vf, "-an"]
    try:
        for i, frame in enumerate(_raw_pipe(args, out_w, out_h)):
            yield frame, start + i / fps
    finally:
        lst.unlink(missing_ok=True)


def read_window(tl: Timeline, t0: float, t1: float, fps: float | None = None) -> list[tuple[np.ndarray, float]]:
    """Full-resolution frames between t0 and t1 (inside one chapter), at source rate or `fps`."""
    ch, local = tl.locate(max(0.0, t0))
    rate = fps or tl.fps
    dur = max(1.0 / rate, min(t1, ch.offset + ch.duration) - (ch.offset + local))
    args = ["-ss", f"{local:.3f}", "-i", str(ch.path), "-t", f"{dur:.3f}", "-vf", f"fps={rate}", "-an"]
    return [(f.copy(), ch.offset + local + i / rate) for i, f in enumerate(_raw_pipe(args, tl.width, tl.height))]


def cut_clip(tl: Timeline, t0: float, t1: float, out: Path) -> Path:
    """H.264 clip [t0, t1] (clamped to one chapter); NVENC when available."""
    ch, local = tl.locate(max(0.0, t0))
    dur = max(0.5, min(t1, ch.offset + ch.duration) - (ch.offset + local))
    out.parent.mkdir(parents=True, exist_ok=True)
    base = [FFMPEG, "-v", "error", "-y", "-ss", f"{local:.3f}", "-i", str(ch.path), "-t", f"{dur:.3f}"]
    for codec in (["-c:v", "h264_nvenc", "-preset", "p5", "-cq", "21"], ["-c:v", "libx264", "-preset", "fast", "-crf", "20"]):
        r = subprocess.run(base + codec + ["-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", str(out)],
                           capture_output=True)
        if r.returncode == 0:
            return out
    raise RuntimeError(f"ffmpeg failed to cut {out.name}: {r.stderr.decode(errors='replace')[-300:]}")
