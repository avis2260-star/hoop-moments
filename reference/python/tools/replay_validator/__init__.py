"""Replay validator: run the stage-1 trigger logic over recorded footage and compare modes."""

from .ground_truth import GroundTruth
from .replay import ALL_MODES, CaptureRecord, ModeResult, run_replay
from .report import ModeSummary, format_report, summarize
from .synthetic import SyntheticScenario, default_scenario

__all__ = [
    "ALL_MODES", "CaptureRecord", "GroundTruth", "ModeResult", "ModeSummary",
    "SyntheticScenario", "default_scenario", "format_report", "run_replay", "summarize",
]
