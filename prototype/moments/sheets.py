"""Contact sheets (JPG) for choosing a team colour or a single player."""

from __future__ import annotations

from pathlib import Path

import cv2
import numpy as np

from .video import Timeline, read_window

CELL_H = 220


def _frame_at(tl: Timeline, t: float, cache: dict) -> np.ndarray | None:
    if t not in cache:
        frames = read_window(tl, t, t + 0.01, fps=tl.fps)
        cache[t] = frames[0][0] if frames else None
    return cache[t]


def _crop(frame: np.ndarray, box: list) -> np.ndarray:
    H, W = frame.shape[:2]
    x1, y1, x2, y2 = box
    pad = 0.15 * (y2 - y1)
    x1, y1, x2, y2 = int(max(0, x1 - pad)), int(max(0, y1 - pad)), int(min(W, x2 + pad)), int(min(H, y2 + pad))
    c = frame[y1:y2, x1:x2]
    return cv2.resize(c, (max(1, int(c.shape[1] * CELL_H / c.shape[0])), CELL_H), interpolation=cv2.INTER_CUBIC)


def _label(img: np.ndarray, text: str) -> np.ndarray:
    out = img.copy()
    cv2.rectangle(out, (0, 0), (out.shape[1], 26), (0, 0, 0), -1)
    cv2.putText(out, text, (6, 19), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (255, 255, 255), 2, cv2.LINE_AA)
    return out


def _row(cells: list[np.ndarray], width: int) -> np.ndarray:
    row = np.full((CELL_H, width, 3), 32, np.uint8)
    x = 0
    for c in cells:
        if x + c.shape[1] > width:
            break
        row[:, x:x + c.shape[1]] = c
        x += c.shape[1] + 6
    return row


def _write(path: Path, img: np.ndarray) -> Path:
    ok, buf = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, 90])
    buf.tofile(str(path))
    return path


def teams_sheet(tl: Timeline, clusters, examples: dict, path: Path, width: int = 1500) -> Path:
    cache: dict = {}
    rows = []
    for c in clusters:
        sw = np.zeros((CELL_H, 200, 3), np.uint8)
        h = c.hex.lstrip("#")
        sw[:] = (int(h[4:6], 16), int(h[2:4], 16), int(h[0:2], 16))
        cells = [_label(sw, f"#{c.index}  {c.share:.0%}")]
        for t, box in examples.get(c.index, []):
            f = _frame_at(tl, t, cache)
            if f is not None:
                cells.append(_crop(f, box))
        rows.append(_row(cells, width))
    return _write(path, np.vstack(rows))


def players_sheet(tl: Timeline, tracks: list[tuple[int, dict]], path: Path, width: int = 1500) -> Path:
    cache: dict = {}
    cells = []
    for tid, span in tracks:
        _, t, box = span["best"]
        f = _frame_at(tl, t, cache)
        if f is None:
            continue
        m0, m1 = int(span["t0"] // 60), int(span["t1"] // 60)
        cells.append(_label(_crop(f, box), f"{tid}  ({m0}-{m1}m)"))
    rows, cur, x = [], [], 0
    for c in cells:
        if x + c.shape[1] > width and cur:
            rows.append(_row(cur, width))
            cur, x = [], 0
        cur.append(c)
        x += c.shape[1] + 6
    if cur:
        rows.append(_row(cur, width))
    return _write(path, np.vstack(rows) if rows else np.zeros((CELL_H, width, 3), np.uint8))
