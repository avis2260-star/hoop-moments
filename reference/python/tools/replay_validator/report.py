"""Summaries and a plain-text comparison report for replay results."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Mapping, Sequence

from .ground_truth import GroundTruth
from .replay import ModeResult


@dataclass
class ModeSummary:
    mode: str
    frames: int
    duration: float
    captures: int
    captures_by_reason: dict[str, int] = field(default_factory=dict)
    suppressed_by_cooldown: int = 0
    detections_skipped_cooldown: int = 0
    detector_runs: int = 0
    lighting_changes: int = 0
    max_captures_per_minute: int = 0
    min_interval: float | None = None
    ms_per_frame: float = 0.0
    # ground-truth dependent (None when not available)
    captures_in_breaks: int | None = None
    events_total: int | None = None
    events_hit: int | None = None
    missed_events: list[float] | None = None
    false_captures: int | None = None
    recall: float | None = None
    precision: float | None = None

    def to_dict(self) -> dict:
        return asdict(self)


def max_in_window(times: Sequence[float], window: float) -> int:
    """Largest number of timestamps inside any half-open window of the given length."""
    times = sorted(times)
    best, start = 0, 0
    for end, t in enumerate(times):
        while t - times[start] >= window:
            start += 1
        best = max(best, end - start + 1)
    return best


def summarize(result: ModeResult, ground_truth: GroundTruth | None = None) -> ModeSummary:
    times = sorted(result.capture_times)
    stats = result.stats
    intervals = [b - a for a, b in zip(times, times[1:])]
    summary = ModeSummary(
        mode=result.mode,
        frames=result.frames,
        duration=result.duration,
        captures=len(times),
        captures_by_reason=dict(stats.get("captures_by_reason", {})),
        suppressed_by_cooldown=stats.get("suppressed_by_cooldown", 0),
        detections_skipped_cooldown=stats.get("detections_skipped_cooldown", 0),
        detector_runs=stats.get("detector_runs", 0),
        lighting_changes=stats.get("lighting_changes", 0),
        max_captures_per_minute=max_in_window(times, 60.0),
        min_interval=min(intervals) if intervals else None,
        ms_per_frame=(1000.0 * result.processing_seconds / result.frames) if result.frames else 0.0,
    )
    if ground_truth is not None:
        summary.captures_in_breaks = sum(1 for t in times if ground_truth.in_break(t))
        if ground_truth.events:
            hit = [e for e in ground_truth.events if any(ground_truth.event_matches(e, t) for t in times)]
            summary.events_total = len(ground_truth.events)
            summary.events_hit = len(hit)
            summary.missed_events = [e for e in ground_truth.events if e not in hit]
            summary.false_captures = sum(
                1 for t in times if not any(ground_truth.event_matches(e, t) for e in ground_truth.events)
            )
            summary.recall = len(hit) / len(ground_truth.events)
            summary.precision = (len(times) - summary.false_captures) / len(times) if times else None
    return summary


def _fmt(value) -> str:
    if value is None:
        return "-"
    if isinstance(value, float):
        return f"{value:.2f}"
    return str(value)


def format_report(
    results: Mapping[str, ModeResult],
    summaries: Mapping[str, ModeSummary],
    ground_truth: GroundTruth | None = None,
    cooldown_seconds: float | None = None,
    show_timeline: bool = True,
) -> str:
    modes = list(summaries)
    first = summaries[modes[0]]
    lines = [f"Replay summary: {first.frames} frames, {first.duration:.1f} s, modes: {', '.join(modes)}"]
    if cooldown_seconds is not None:
        lines.append(f"cooldown: {cooldown_seconds:.2f} s")
    lines.append("")

    reasons = sorted({r for s in summaries.values() for r in s.captures_by_reason})
    rows: list[tuple[str, list]] = [("captures", [summaries[m].captures for m in modes])]
    for reason in reasons:
        rows.append((f"  via {reason}", [summaries[m].captures_by_reason.get(reason, 0) for m in modes]))
    rows += [
        ("suppressed by cooldown (frames)", [summaries[m].suppressed_by_cooldown for m in modes]),
        ("detector runs skipped (cooldown)", [summaries[m].detections_skipped_cooldown for m in modes]),
        ("detector runs", [summaries[m].detector_runs for m in modes]),
        ("lighting jumps ignored", [summaries[m].lighting_changes for m in modes]),
        ("max captures / 60 s", [summaries[m].max_captures_per_minute for m in modes]),
        ("min interval between captures (s)", [summaries[m].min_interval for m in modes]),
    ]
    if ground_truth is not None:
        rows.append(("captures during breaks", [summaries[m].captures_in_breaks for m in modes]))
        if ground_truth.events:
            rows += [
                ("events hit", [f"{summaries[m].events_hit}/{summaries[m].events_total}" for m in modes]),
                ("false captures", [summaries[m].false_captures for m in modes]),
                ("recall", [summaries[m].recall for m in modes]),
                ("precision", [summaries[m].precision for m in modes]),
            ]
    rows.append(("avg ms / frame", [summaries[m].ms_per_frame for m in modes]))

    label_w = max(len(r[0]) for r in rows) + 2
    col_w = max(12, *(len(m) + 2 for m in modes))
    lines.append("metric".ljust(label_w) + "".join(m.rjust(col_w) for m in modes))
    lines.append("-" * (label_w + col_w * len(modes)))
    for label, values in rows:
        lines.append(label.ljust(label_w) + "".join(_fmt(v).rjust(col_w) for v in values))

    if ground_truth is not None and ground_truth.breaks:
        lines.append("")
        lines.append("Break flooding check:")
        for m in modes:
            n = summaries[m].captures_in_breaks or 0
            verdict = "OK (no captures during breaks)" if n == 0 else f"FLOODING: {n} capture(s) during breaks"
            lines.append(f"  {m:<14} {verdict}")

    if show_timeline:
        lines.append("")
        lines.append("Capture timeline (seconds):")
        for m in modes:
            items = [f"{c.timestamp:.2f}[{c.reason}]" for c in results[m].captures]
            lines.append(f"  {m:<14} " + (", ".join(items) if items else "(none)"))
            missed = summaries[m].missed_events
            if missed:
                lines.append(f"  {'':<14} missed events: " + ", ".join(f"{e:.2f}" for e in missed))
    return "\n".join(lines)
