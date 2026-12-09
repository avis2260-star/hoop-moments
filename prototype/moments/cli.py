"""python -m moments <command> ...

  analyze  VIDEO [VIDEO ...] --out DIR   pose + tracking pass (GPU), cached in DIR
  teams    DIR                           suggest jersey colours -> DIR/teams.jpg
  players  DIR --team T                  one crop per player track -> DIR/players.jpg
  pick     DIR (--team T | --player IDS) score, select N moments, export photos/crops/clips + gallery.html
  collect  DIR selection.json DEST       copy the photos/clips chosen in the gallery
  pro      DIR --moments 3,12,...         'pro photographer' finish: HDR, composition, AI upscale, background blur

T = a cluster number from `teams` (e.g. 0) or a colour like "#f05121".
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

from . import analyze as A
from . import features as F
from . import teams as T
from .export import export_moments
from .gallery import collect, write_gallery
from .picking import select_moments
from .scoring import score_frames
from .sheets import players_sheet, teams_sheet
from .video import Timeline, probe


def _polygon(text: str | None) -> np.ndarray | None:
    if not text:
        return None
    pts = [tuple(float(v) for v in p.split(",")) for p in text.split()]
    if len(pts) < 3:
        raise SystemExit("--court needs at least 3 points: 'x,y x,y x,y ...' (source pixels)")
    return np.array(pts, np.float32)


def _ranges(text: str | None) -> list[tuple[float, float]]:
    """'0-120,2300-2650' (seconds) -> [(0,120), (2300,2650)]."""
    if not text:
        return []
    out = []
    for part in text.split(","):
        a, b = part.split("-")
        out.append((float(a), float(b)))
    return out


def _palette(out: Path, team: str) -> list[np.ndarray]:
    """Index 0 = the requested team colour; the other suggested clusters are the 'rest'."""
    clusters = json.loads((out / "teams.json").read_text(encoding="utf-8")) if (out / "teams.json").exists() else []
    labs = [np.array(c["lab"]) for c in clusters]
    if team.startswith("#"):
        target = F.hex_to_lab(team)
        if labs:  # use the camera's rendering of that shirt: the nearest suggested cluster by hue
            target = min(labs, key=lambda l: F.team_distance(l, target))
    else:
        if not labs:
            raise SystemExit("run `teams` first (or pass a colour like #f05121)")
        target = labs[int(team)]
    return [target] + [l for l in labs if F.team_distance(l, target) > 12]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="python -m moments", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    a = sub.add_parser("analyze")
    a.add_argument("videos", nargs="+")
    a.add_argument("--out", required=True, type=Path)
    a.add_argument("--fps", type=float, default=10.0)
    a.add_argument("--start", type=float, default=0.0, help="seconds on the joined timeline")
    a.add_argument("--duration", type=float)
    a.add_argument("--court", help="court polygon in source pixels: 'x,y x,y x,y ...'")
    a.add_argument("--pose-model", default="yolo11m-pose.pt")
    a.add_argument("--no-ball", action="store_true")

    t = sub.add_parser("teams")
    t.add_argument("out", type=Path)
    t.add_argument("--k", type=int, default=4)

    p = sub.add_parser("players")
    p.add_argument("out", type=Path)
    p.add_argument("--team", required=True)
    p.add_argument("--min-seconds", type=float, default=4.0)

    k = sub.add_parser("pick")
    k.add_argument("out", type=Path)
    g = k.add_mutually_exclusive_group(required=True)
    g.add_argument("--team")
    g.add_argument("--player", help="track ids from players.jpg, comma separated")
    k.add_argument("--count", type=int, default=100)
    k.add_argument("--min-gap", type=float, default=2.5)
    k.add_argument("--min-score", type=float, default=0.25)
    k.add_argument("--exclude", help="time ranges to skip (warm-up, half time): '0-120,2300-2650'")
    k.add_argument("--no-clips", action="store_true")
    k.add_argument("--no-refine", action="store_true")
    k.add_argument("--name", default="moments", help="output sub-folder name")

    c = sub.add_parser("collect")
    c.add_argument("out", type=Path)
    c.add_argument("selection", type=Path)
    c.add_argument("dest", type=Path)

    r = sub.add_parser("pro")
    r.add_argument("out", type=Path)
    r.add_argument("--moments", required=True, help="moment numbers from the gallery, comma separated")
    r.add_argument("--team", help="shirt colour of the subject, e.g. #f05121 (picks the right player when people overlap)")

    args = ap.parse_args(argv)

    if args.cmd == "analyze":
        tl = probe(args.videos)
        print(f"timeline: {len(tl.chapters)} file(s), {tl.width}x{tl.height} @ {tl.fps:.2f} fps, {tl.duration / 60:.1f} min")
        A.analyze(tl, args.out, fps=args.fps, start=args.start, duration=args.duration, court=_polygon(args.court),
                  pose_model=args.pose_model, ball_model=None if args.no_ball else "yolo11m.pt")
        return 0

    if args.cmd == "pro":
        from .pro import run
        print(f"compare: {run(args.out, [int(x) for x in args.moments.split(',')], team_color=args.team)}")
        return 0

    meta, frames = A.load(args.out)
    tl = Timeline.from_json(meta["timeline"])

    if args.cmd == "teams":
        clusters = T.suggest_clusters(frames, k=args.k)
        (args.out / "teams.json").write_text(json.dumps(
            [{"index": c.index, "hex": c.hex, "share": round(c.share, 3), "lab": [round(v, 2) for v in c.lab]} for c in clusters],
            indent=2), encoding="utf-8")
        sheet = teams_sheet(tl, clusters, T.cluster_examples(frames, clusters), args.out / "teams.jpg")
        for c in clusters:
            print(f"  #{c.index}: {c.hex}  ({c.share:.0%} of on-court shirts)")
        print(f"sheet: {sheet}")
        return 0

    if args.cmd == "players":
        teams = T.track_teams(frames, _palette(args.out, args.team))
        spans = T.track_spans(frames)
        chosen = sorted(((tid, s) for tid, s in spans.items()
                         if teams.get(tid) == 0 and s["t1"] - s["t0"] >= args.min_seconds and s["in"] >= 0.5 * s["n"]),
                        key=lambda x: x[1]["t0"])
        sheet = players_sheet(tl, chosen, args.out / "players.jpg")
        print(f"{len(chosen)} player tracks -> {sheet}")
        return 0

    if args.cmd == "pick":
        palette = _palette(args.out, args.team) if args.team else None
        if args.player:
            seeds = {int(x) for x in args.player.split(",")}
            spans_team = T.track_teams(frames, _palette(args.out, "0")) if (args.out / "teams.json").exists() else {}
            subjects = T.link_player(frames, seeds, spans_team)
            print(f"player tracks: {sorted(seeds)} -> linked {len(subjects)} track(s)")
        else:
            teams = T.track_teams(frames, palette)
            subjects = {tid for tid, team in teams.items() if team == 0}
            print(f"team tracks: {len(subjects)}")
        scored = score_frames(frames, subjects, (tl.width, tl.height))
        moments = select_moments(scored, args.count, min_gap=args.min_gap, min_score=args.min_score, exclude=_ranges(args.exclude))
        print(f"selected {len(moments)} moments from {len(scored)} scored detections")
        out = args.out / args.name
        export_moments(tl, moments, out, clips=not args.no_clips, refine=not args.no_refine)
        print(f"gallery: {write_gallery(out)}")
        return 0

    if args.cmd == "collect":
        print(f"copied {collect(args.out, args.selection, args.dest)} file(s) to {args.dest}")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
