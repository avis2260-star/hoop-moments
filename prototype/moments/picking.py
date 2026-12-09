"""Turn per-detection scores into N distinct moments spread over the game."""

from __future__ import annotations

import math
from collections import Counter
from dataclasses import dataclass

from .scoring import Scored


@dataclass
class Moment:
    t: float
    track: int
    box: list
    score: float
    cues: dict

    @property
    def tags(self) -> list[str]:
        names = {"jump": "jump", "arms": "arms_up", "speed": "speed", "ball": "ball"}
        return [names[k] for k, v in self.cues.items() if v >= 0.5]


def select_moments(scored: list[Scored], count: int = 100, *, min_gap: float = 2.5, min_score: float = 0.25,
                   segment_seconds: float = 300.0, per_track: int = 6, exclude: list[tuple[float, float]] | None = None) -> list[Moment]:
    """Greedy best-first with: one moment per `min_gap` window, at most ~2.5x the even share per
    time segment (spread over the game), and a cap per track id (variety of players)."""
    exclude = exclude or []
    cands = [s for s in scored if s.score >= min_score and not any(a <= s.t <= b for a, b in exclude)]
    if not cands:
        return []
    t0, t1 = min(s.t for s in cands), max(s.t for s in cands)
    n_seg = max(1, math.ceil((t1 - t0 + 1e-6) / segment_seconds))
    seg_cap = max(2, math.ceil(count / n_seg * 2.5))

    chosen: list[Scored] = []
    per_seg: Counter = Counter()
    per_tr: Counter = Counter()
    for s in sorted(cands, key=lambda s: -s.score):
        if len(chosen) >= count:
            break
        seg = int((s.t - t0) // segment_seconds)
        if per_seg[seg] >= seg_cap or per_tr[s.track] >= per_track:
            continue
        if any(abs(s.t - c.t) < min_gap for c in chosen):
            continue
        chosen.append(s)
        per_seg[seg] += 1
        per_tr[s.track] += 1
    return [Moment(s.t, s.track, s.box, s.score, s.cues) for s in sorted(chosen, key=lambda s: s.t)]
