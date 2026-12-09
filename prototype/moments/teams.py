"""Jersey colours: suggest team clusters, assign tracks to a team, pick / link a single player."""

from __future__ import annotations

from collections import Counter, defaultdict
from dataclasses import dataclass

import cv2
import numpy as np

from . import features as F


@dataclass
class ColorCluster:
    index: int
    lab: np.ndarray
    share: float

    @property
    def hex(self) -> str:
        return F.cie_to_hex(self.lab)


def _court_jerseys(frames: list[dict], min_height: float = 70) -> list[tuple[float, dict]]:
    out = []
    for fr in frames:
        for p in fr["p"]:
            if p["in"] and p["j"] is not None and p["b"][3] - p["b"][1] >= min_height:
                out.append((fr["t"], p))
    return out


def suggest_clusters(frames: list[dict], k: int = 4, seed: int = 1) -> list[ColorCluster]:
    """k-means over shirt colours of on-court players (lightness down-weighted)."""
    samples = _court_jerseys(frames)
    if len(samples) < k:
        raise ValueError("not enough on-court detections to suggest team colours")
    data = np.array([p["j"] for _, p in samples], np.float32)
    data[:, 0] *= 0.5
    cv2.setRNGSeed(seed)
    _, labels, centers = cv2.kmeans(data, k, None, (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 50, 0.2), 5,
                                    cv2.KMEANS_PP_CENTERS)
    counts = Counter(labels.ravel().tolist())
    clusters = []
    for i, c in enumerate(centers):
        lab = c.astype(float).copy()
        lab[0] /= 0.5
        clusters.append(ColorCluster(i, lab, counts[i] / len(samples)))
    clusters.sort(key=lambda c: -c.share)
    for i, c in enumerate(clusters):
        c.index = i
    return clusters


def cluster_examples(frames: list[dict], clusters: list[ColorCluster], per_cluster: int = 6) -> dict[int, list[tuple[float, list]]]:
    """Largest, well-separated detections per cluster: (t, box) for contact sheets."""
    best: dict[int, list[tuple[float, float, list]]] = defaultdict(list)
    for t, p in _court_jerseys(frames, 90):
        d = [F.delta_e(p["j"], c.lab) for c in clusters]
        i = int(np.argmin(d))
        if d[i] < 20:
            best[i].append((p["b"][3] - p["b"][1], t, p["b"]))
    out = {}
    for i, items in best.items():
        items.sort(key=lambda x: -x[0])
        chosen: list[tuple[float, list]] = []
        for _, t, b in items:
            if all(abs(t - ct) > 20 for ct, _ in chosen):
                chosen.append((t, b))
            if len(chosen) == per_cluster:
                break
        out[i] = chosen
    return out


def track_teams(frames: list[dict], palette: list[np.ndarray], max_de: float = 28.0) -> dict[int, int]:
    """Majority vote per track: index into `palette` (nearest colour within max_de), -1 = none."""
    votes: dict[int, Counter] = defaultdict(Counter)
    for fr in frames:
        for p in fr["p"]:
            if p["j"] is None:
                continue
            d = [F.team_distance(p["j"], c) for c in palette]
            i = int(np.argmin(d))
            votes[p["id"]][i if d[i] <= max_de else -1] += 1
    result = {}
    for tid, c in votes.items():
        team, n = c.most_common(1)[0]
        result[tid] = team if n >= 0.5 * sum(c.values()) else -1
    return result


def track_spans(frames: list[dict]) -> dict[int, dict]:
    """Per track: first/last time, positions and the largest detection (for player sheets)."""
    spans: dict[int, dict] = {}
    for fr in frames:
        for p in fr["p"]:
            s = spans.setdefault(p["id"], {"t0": fr["t"], "t1": fr["t"], "first": p["b"], "last": p["b"],
                                           "best": (0.0, fr["t"], p["b"]), "n": 0, "in": 0})
            s["t1"], s["last"], s["n"] = fr["t"], p["b"], s["n"] + 1
            s["in"] += int(p["in"])
            h = p["b"][3] - p["b"][1]
            if h > s["best"][0]:
                s["best"] = (h, fr["t"], p["b"])
    return spans


def link_player(frames: list[dict], seeds: set[int], teams: dict[int, int], max_gap: float = 1.2) -> set[int]:
    """Follow a chosen player across track breaks: same team, starts soon after and close to where
    the previous track ended, and never overlaps the chosen tracks in time."""
    spans = track_spans(frames)
    chosen = {s for s in seeds if s in spans}
    team = Counter(teams.get(s, -1) for s in chosen).most_common(1)[0][0] if chosen else -1
    changed = True
    while changed:
        changed = False
        busy = [(spans[c]["t0"], spans[c]["t1"]) for c in chosen]
        for tid, s in spans.items():
            if tid in chosen or teams.get(tid, -1) != team:
                continue
            if any(not (s["t1"] < a or s["t0"] > b) for a, b in busy):
                continue
            for c in chosen:
                gap = s["t0"] - spans[c]["t1"]
                if 0 <= gap <= max_gap:
                    lb, fb = spans[c]["last"], s["first"]
                    h = max(lb[3] - lb[1], 1)
                    dist = np.hypot((lb[0] + lb[2] - fb[0] - fb[2]) / 2, lb[3] - fb[3])
                    if dist <= 1.5 * h:
                        chosen.add(tid)
                        changed = True
                        break
    return chosen
