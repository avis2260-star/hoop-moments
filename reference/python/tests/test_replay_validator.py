"""End-to-end: synthetic clip with ground truth through all three modes + frame sources + CLI."""

import io
import json
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

import cv2
import numpy as np

from trigger import load_config
from tools.replay_validator import GroundTruth, ModeResult, default_scenario, run_replay, summarize
from tools.replay_validator.cli import main
from tools.replay_validator.frame_sources import iter_frame_dir, iter_video, write_image
from tools.replay_validator.replay import CaptureRecord
from tools.replay_validator.report import format_report, max_in_window


class SyntheticReplayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scenario = default_scenario()
        cls.gt = scenario.ground_truth()
        cls.config = load_config(overrides=scenario.config_overrides)
        cls.results = run_replay(scenario.frames(), cls.config)
        cls.s = {m: summarize(r, cls.gt) for m, r in cls.results.items()}

    def test_combined_hits_every_event_without_break_captures(self):
        s = self.s["combined"]
        self.assertEqual(s.events_hit, s.events_total, s.missed_events)
        self.assertEqual(s.captures_in_breaks, 0)
        self.assertEqual(s.false_captures, 0)

    def test_combined_uses_fallback_for_hidden_ball(self):
        s = self.s["combined"]
        self.assertEqual(s.captures_by_reason.get("strong_motion_fallback"), 1)
        fallback = [c for c in self.results["combined"].captures if c.reason == "strong_motion_fallback"]
        self.assertTrue(self.gt.event_matches(23.0, fallback[0].timestamp))

    def test_objects_mode_misses_hidden_ball_event(self):
        self.assertIn(23.0, self.s["objects"].missed_events)
        self.assertEqual(self.s["objects"].captures_in_breaks, 0)

    def test_motion_only_floods_breaks(self):
        self.assertGreaterEqual(self.s["motion_only"].captures_in_breaks, 2)
        self.assertGreater(self.s["motion_only"].false_captures, 0)

    def test_cooldown_respected_in_every_mode(self):
        for mode, s in self.s.items():
            with self.subTest(mode=mode):
                if s.min_interval is not None:
                    self.assertGreaterEqual(s.min_interval, self.config.cooldown_seconds - 1e-9)

    def test_tip_in_absorbed_by_cooldown(self):
        # shot B (15.5) and the tip-in (16.3) produce a single capture
        times = [c.timestamp for c in self.results["combined"].captures]
        self.assertEqual(len([t for t in times if 14.0 <= t <= 17.5]), 1)
        self.assertGreater(self.s["combined"].detections_skipped_cooldown, 0)

    def test_gate_saves_model_runs(self):
        self.assertLess(self.s["combined"].detector_runs, self.s["objects"].detector_runs / 2)

    def test_lighting_jump_counted(self):
        self.assertEqual(self.s["combined"].lighting_changes, 1)

    def test_report_text(self):
        text = format_report(self.results, self.s, self.gt, self.config.cooldown_seconds)
        self.assertIn("Break flooding check", text)
        self.assertIn("FLOODING", text)
        self.assertIn("combined       OK", text)


class ReportUnitTests(unittest.TestCase):
    def test_max_in_window(self):
        self.assertEqual(max_in_window([], 60), 0)
        self.assertEqual(max_in_window([0, 10, 20, 59.9, 60, 61], 60), 5)

    def test_summarize_metrics(self):
        r = ModeResult("x", [CaptureRecord(i, t, "motion", "hoop", None) for i, t in enumerate([1.0, 5.0, 9.5])],
                       {"captures_by_reason": {"motion": 3}}, frames=100, duration=10.0)
        gt = GroundTruth(events=(5.5, 20.0), breaks=((9.0, 10.0),), tolerance_before=1.0, tolerance_after=0.5)
        s = summarize(r, gt)
        self.assertEqual((s.events_hit, s.events_total, s.false_captures, s.captures_in_breaks), (1, 2, 2, 1))
        self.assertEqual(s.missed_events, [20.0])
        self.assertAlmostEqual(s.min_interval, 4.0)
        self.assertAlmostEqual(s.precision, 1 / 3)

    def test_ground_truth_validation(self):
        with self.assertRaises(ValueError):
            GroundTruth(breaks=((5.0, 1.0),))


class FrameSourceAndCliTests(unittest.TestCase):
    def test_frame_dir_with_non_ascii_path(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp) / "פריימים"
            d.mkdir()
            for i in (10, 2, 1):  # natural sort: 1, 2, 10
                write_image(d / f"f{i}.png", np.full((20, 30, 3), i, np.uint8))
            frames = list(iter_frame_dir(d, fps=10))
        self.assertEqual([round(t, 2) for _, t in frames], [0.0, 0.1, 0.2])
        self.assertEqual([int(f[0, 0, 0]) for f, _ in frames], [1, 2, 10])

    def test_video_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "clip.avi"
            writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"MJPG"), 20.0, (64, 48))
            if not writer.isOpened():
                self.skipTest("no video encoder available in this OpenCV build")
            for i in range(10):
                writer.write(np.full((48, 64, 3), i * 20, np.uint8))
            writer.release()
            frames = list(iter_video(path))
        self.assertEqual(len(frames), 10)
        self.assertAlmostEqual(frames[-1][1], 9 / 20.0)

    def test_cli_synthetic_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "report.json"
            buf = io.StringIO()
            with redirect_stdout(buf):
                code = main(["--synthetic", "--modes", "combined,motion_only", "--json-out", str(out)])
            payload = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(code, 0)
        self.assertIn("Replay summary", buf.getvalue())
        self.assertEqual(set(payload["modes"]), {"combined", "motion_only"})
        self.assertEqual(payload["modes"]["combined"]["summary"]["captures_in_breaks"], 0)

    def test_cli_frames_folder_with_events(self):
        with tempfile.TemporaryDirectory() as tmp:
            with redirect_stdout(io.StringIO()):
                main(["--export-synthetic", tmp])
                buf = io.StringIO()
                with redirect_stdout(buf):
                    code = main(["--frames", tmp, "--fps", "15", "--events", str(Path(tmp) / "events.json"),
                                 "--modes", "combined", "--no-timeline"])
        self.assertEqual(code, 0)
        self.assertIn("events hit", buf.getvalue())

    def test_cli_rejects_bad_mode(self):
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(main(["--synthetic", "--modes", "turbo"]), 2)


if __name__ == "__main__":
    unittest.main()
