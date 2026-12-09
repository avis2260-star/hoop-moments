"""Command line: python -m tools.replay_validator (--video F | --frames DIR | --synthetic) [options]"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Sequence

from trigger import ConfigError, load_config

from .frame_sources import iter_frame_dir, iter_video
from .ground_truth import GroundTruth
from .replay import ALL_MODES, run_replay
from .report import format_report, summarize
from .synthetic import default_scenario


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="python -m tools.replay_validator",
        description="Replay recorded footage through the stage-1 trigger logic and compare modes.",
    )
    src = p.add_mutually_exclusive_group(required=True)
    src.add_argument("--video", type=Path, help="video file to replay")
    src.add_argument("--frames", type=Path, help="folder of recorded frames (sorted by name)")
    src.add_argument("--synthetic", action="store_true", help="built-in synthetic clip with ground truth")
    src.add_argument("--export-synthetic", type=Path, metavar="DIR",
                     help="write the synthetic clip as PNG frames + events.json into DIR and exit")
    p.add_argument("--fps", type=float, help="frame rate (frames folder: default 30; video: override)")
    p.add_argument("--config", type=Path, help="trigger config JSON (default config/trigger_defaults.json)")
    p.add_argument("--modes", default=",".join(ALL_MODES), help=f"comma list from {', '.join(ALL_MODES)}")
    p.add_argument("--cooldown", type=float, help="override cooldown_seconds")
    p.add_argument("--events", type=Path, help="ground-truth JSON (events / breaks); see ground_truth.py")
    p.add_argument("--max-frames", type=int, help="stop after N frames")
    p.add_argument("--json-out", type=Path, help="also write the full summary + capture list as JSON")
    p.add_argument("--no-timeline", action="store_true", help="hide the per-mode capture timeline")
    return p


def main(argv: Sequence[str] | None = None) -> int:
    args = build_parser().parse_args(argv)

    if args.export_synthetic:
        out = default_scenario().export(args.export_synthetic)
        print(f"synthetic frames written to {out} (fps {default_scenario().fps:g})")
        return 0

    overrides: dict = {}
    ground_truth: GroundTruth | None = None
    if args.synthetic:
        scenario = default_scenario()
        overrides.update(scenario.config_overrides)
        ground_truth = scenario.ground_truth()
        frames = scenario.frames()
    elif args.video:
        frames = iter_video(args.video, fps=args.fps, max_frames=args.max_frames)
    else:
        frames = iter_frame_dir(args.frames, fps=args.fps or 30.0, max_frames=args.max_frames)

    if args.cooldown is not None:
        overrides["cooldown_seconds"] = args.cooldown
    if args.events:
        ground_truth = GroundTruth.load(args.events)

    try:
        config = load_config(args.config, overrides or None)
    except ConfigError as exc:
        print(f"config error: {exc}", file=sys.stderr)
        return 2

    modes = [m.strip() for m in args.modes.split(",") if m.strip()]
    bad = [m for m in modes if m not in ALL_MODES]
    if bad:
        print(f"unknown mode(s): {bad}; choose from {ALL_MODES}", file=sys.stderr)
        return 2

    if args.synthetic and args.max_frames:
        import itertools
        frames = itertools.islice(frames, args.max_frames)

    try:
        results = run_replay(frames, config, modes)
    except (FileNotFoundError, IOError) as exc:
        print(f"input error: {exc}", file=sys.stderr)
        return 2

    summaries = {m: summarize(results[m], ground_truth) for m in modes}
    print(format_report(results, summaries, ground_truth, config.cooldown_seconds, not args.no_timeline))

    if args.json_out:
        payload = {
            "config": {"cooldown_seconds": config.cooldown_seconds, "rois": [r.to_dict() for r in config.rois]},
            "ground_truth": ground_truth.to_dict() if ground_truth else None,
            "modes": {
                m: {
                    "summary": summaries[m].to_dict(),
                    "captures": [c.to_dict() for c in results[m].captures],
                }
                for m in modes
            },
        }
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        print(f"\nJSON written to {args.json_out}")
    return 0
