"""TriggerEngine behaviour: preferred object trigger, strong-motion fallback, cooldown, modes."""

import json
import unittest

import numpy as np

from trigger import CallbackDetector, CaptureReason, TriggerEngine
from helpers import (ball_at_center, blank, make_config, nothing, small_motion_frames,
                     strong_motion_frames)

FPS = 10.0


def run(engine, frames, t0=0.0, fps=FPS):
    return [engine.process(f, t0 + i / fps) for i, f in enumerate(frames)]


def captures(decisions):
    return [d for d in decisions if d.should_capture]


class CombinedModeTests(unittest.TestCase):
    def test_static_scene_never_runs_the_model(self):
        det = CallbackDetector(ball_at_center())
        engine = TriggerEngine(make_config(), det, "combined")
        out = run(engine, [blank()] * 30)
        self.assertEqual(captures(out), [])
        self.assertEqual(det.calls, 0, "detector must stay idle without motion (gatekeeper)")

    def test_motion_plus_ball_fires_object_trigger(self):
        det = CallbackDetector(ball_at_center(0.9))
        engine = TriggerEngine(make_config(), det, "combined")
        out = run(engine, small_motion_frames(5))
        shots = captures(out)
        self.assertEqual(len(shots), 1)
        self.assertEqual(shots[0].frame_index, 1)  # frame 0 is the motion warm-up
        self.assertIs(shots[0].reason, CaptureReason.OBJECT)
        self.assertEqual(shots[0].roi_name, "hoop")
        self.assertTrue(shots[0].detector_ran)

    def test_motion_without_ball_does_not_fire(self):
        det = CallbackDetector(nothing)
        engine = TriggerEngine(make_config(), det, "combined")
        out = run(engine, small_motion_frames(30))
        self.assertEqual(captures(out), [])
        self.assertGreater(det.calls, 0)

    def test_low_confidence_and_wrong_label_ignored(self):
        for fn in (ball_at_center(0.3), ball_at_center(0.95, label="hoop")):
            with self.subTest():
                engine = TriggerEngine(make_config(), CallbackDetector(fn), "combined")
                self.assertEqual(captures(run(engine, small_motion_frames(20))), [])

    def test_trigger_labels_configurable(self):
        cfg = make_config(detection={"trigger_labels": ["ball", "hoop"]})
        engine = TriggerEngine(cfg, CallbackDetector(ball_at_center(0.95, label="hoop")), "combined")
        self.assertEqual(len(captures(run(engine, small_motion_frames(5)))), 1)

    def test_model_cadence_run_every_n_frames(self):
        det = CallbackDetector(nothing)
        engine = TriggerEngine(make_config(detection={"run_every_n_frames": 3}), det, "combined")
        out = run(engine, small_motion_frames(31))  # 30 frames with motion after warm-up
        self.assertEqual(det.calls, 10)
        self.assertEqual(engine.stats.detector_runs, 10)
        self.assertEqual(sum(d.detector_ran for d in out), 10)

    def test_lighting_jump_is_ignored(self):
        det = CallbackDetector(ball_at_center())
        engine = TriggerEngine(make_config(), det, "combined")
        out = run(engine, [blank(80)] * 3 + [blank(200)] * 3)
        self.assertEqual(captures(out), [])
        self.assertTrue(out[3].lighting_change)
        self.assertEqual(engine.stats.lighting_changes, 1)
        self.assertEqual(det.calls, 0)


class FallbackTests(unittest.TestCase):
    def test_strong_motion_fallback_after_consecutive_frames(self):
        cfg = make_config(motion={"strong_motion_consecutive_frames": 3})
        engine = TriggerEngine(cfg, CallbackDetector(nothing), "combined")
        out = run(engine, [blank()] + strong_motion_frames(6))
        self.assertGreater(out[1].motion.roi_ratios["hoop"], cfg.motion.strong_motion_ratio)
        shots = captures(out)
        self.assertEqual(len(shots), 1)
        self.assertIs(shots[0].reason, CaptureReason.MOTION_FALLBACK)
        self.assertEqual(shots[0].frame_index, 3)  # 3rd consecutive strong frame

    def test_short_burst_of_strong_motion_does_not_fire(self):
        cfg = make_config(motion={"strong_motion_consecutive_frames": 3})
        engine = TriggerEngine(cfg, CallbackDetector(nothing), "combined")
        # one textured frame = 2 strong diffs (appear + disappear) < 3 consecutive required
        frames = [blank()] + strong_motion_frames(1) + [blank()] * 3 + strong_motion_frames(1, seed=5) + [blank()] * 3
        self.assertEqual(captures(run(engine, frames)), [])

    def test_object_trigger_preferred_over_fallback(self):
        engine = TriggerEngine(make_config(), CallbackDetector(ball_at_center()), "combined")
        shots = captures(run(engine, [blank()] + strong_motion_frames(6)))
        self.assertIs(shots[0].reason, CaptureReason.OBJECT)

    def test_fallback_uses_longer_cooldown(self):
        cfg = make_config(cooldown_seconds=1.0, fallback_cooldown_seconds=3.0)
        engine = TriggerEngine(cfg, CallbackDetector(nothing), "combined")
        out = run(engine, [blank()] + strong_motion_frames(80))  # 8 s of non-stop scramble
        times = [d.timestamp for d in captures(out)]
        self.assertGreaterEqual(len(times), 2)
        self.assertTrue(all(b - a >= 3.0 - 1e-9 for a, b in zip(times, times[1:])), times)
        self.assertGreater(engine.stats.suppressed_by_cooldown, 0)

    def test_objects_mode_has_no_fallback(self):
        engine = TriggerEngine(make_config(), CallbackDetector(nothing), "objects")
        self.assertEqual(captures(run(engine, [blank()] + strong_motion_frames(20))), [])


class CooldownTests(unittest.TestCase):
    def test_cooldown_blocks_then_allows(self):
        cfg = make_config(cooldown_seconds=2.0, detection={"run_every_n_frames": 1, "run_during_cooldown": True})
        engine = TriggerEngine(cfg, CallbackDetector(ball_at_center()), "combined")
        out = run(engine, small_motion_frames(61))  # 6 s of ball + motion at 10 fps
        times = [d.timestamp for d in captures(out)]
        self.assertEqual(times, [0.1, 2.1, 4.1])
        blocked = [d for d in out if d.suppressed]
        self.assertTrue(blocked)
        self.assertTrue(all(d.blocked_by == "cooldown" and d.candidate is CaptureReason.OBJECT for d in blocked))
        self.assertEqual(engine.stats.suppressed_by_cooldown, len(blocked))
        self.assertAlmostEqual(out[11].cooldown_remaining, 1.0)

    def test_detector_skipped_during_cooldown_by_default(self):
        det = CallbackDetector(ball_at_center())
        cfg = make_config(cooldown_seconds=2.0, detection={"run_every_n_frames": 1})
        engine = TriggerEngine(cfg, det, "combined")
        out = run(engine, small_motion_frames(15))  # capture at 0.1 s, cooldown until 2.1 s
        self.assertEqual(len(captures(out)), 1)
        self.assertEqual(det.calls, 1, "model must not run while the cooldown is active")
        self.assertEqual(engine.stats.detections_skipped_cooldown, 13)

    def test_cooldown_prevents_flooding_in_motion_only(self):
        engine = TriggerEngine(make_config(cooldown_seconds=2.0), None, "motion_only")
        out = run(engine, small_motion_frames(101))  # 10 s of constant ROI motion
        times = [d.timestamp for d in captures(out)]
        self.assertEqual(len(times), 5)
        self.assertTrue(all(b - a >= 2.0 - 1e-9 for a, b in zip(times, times[1:])))
        self.assertTrue(all(d.reason is CaptureReason.MOTION for d in captures(out)))

    def test_zero_cooldown_allows_every_frame(self):
        cfg = make_config(cooldown_seconds=0.0, detection={"run_every_n_frames": 1})
        engine = TriggerEngine(cfg, CallbackDetector(ball_at_center()), "combined")
        self.assertEqual(len(captures(run(engine, small_motion_frames(6)))), 5)

    def test_clock_going_backwards_resets_cooldown(self):
        cfg = make_config(cooldown_seconds=5.0, detection={"run_every_n_frames": 1})
        engine = TriggerEngine(cfg, CallbackDetector(ball_at_center()), "combined")
        first = run(engine, small_motion_frames(3), t0=100.0)
        second = run(engine, small_motion_frames(3), t0=0.0)  # new clip starts at t=0
        self.assertEqual(len(captures(first)), 1)
        self.assertEqual(len(captures(second)), 1)

    def test_reset_clears_state(self):
        engine = TriggerEngine(make_config(), CallbackDetector(ball_at_center()), "combined")
        run(engine, small_motion_frames(5))
        engine.reset()
        self.assertIsNone(engine.last_capture_timestamp)
        self.assertEqual(engine.stats.frames, 0)
        self.assertEqual(len(captures(run(engine, small_motion_frames(5)))), 1)


class ModesAndApiTests(unittest.TestCase):
    def test_objects_mode_runs_without_motion(self):
        det = CallbackDetector(ball_at_center())
        engine = TriggerEngine(make_config(detection={"run_every_n_frames": 1}), det, "objects")
        shots = captures(run(engine, [blank()] * 5))
        self.assertEqual(len(shots), 1)
        self.assertEqual(shots[0].frame_index, 0)
        self.assertIs(shots[0].reason, CaptureReason.OBJECT)

    def test_motion_only_needs_no_detector_others_do(self):
        TriggerEngine(make_config(), None, "motion_only")
        for mode in ("objects", "combined"):
            with self.assertRaises(ValueError):
                TriggerEngine(make_config(), None, mode)

    def test_from_config_builds_default_detector(self):
        engine = TriggerEngine.from_config(make_config(model={"backend": "color"}))
        self.assertEqual(engine.mode.value, "combined")
        self.assertEqual(engine.detector.backend, "color")

    def test_decision_is_json_serialisable(self):
        engine = TriggerEngine(make_config(), CallbackDetector(ball_at_center()), "combined")
        d = captures(run(engine, small_motion_frames(3)))[0]
        payload = json.loads(json.dumps(d.to_dict()))
        self.assertEqual(payload["reason"], "object_detection")
        self.assertEqual(payload["detections"][0]["label"], "ball")
        self.assertIn("boundingBox", payload["detections"][0])

    def test_invalid_timestamp(self):
        engine = TriggerEngine(make_config(), None, "motion_only")
        with self.assertRaises(ValueError):
            engine.process(blank(), float("nan"))

    def test_detection_center_must_be_inside_roi(self):
        # A detection entirely outside the ROI crop is clipped away and can never trigger.
        def far_away(image):
            from trigger import BoundingBox, Detection
            return [Detection("ball", BoundingBox(-500, -500, 10, 10), 0.99)]
        engine = TriggerEngine(make_config(), CallbackDetector(far_away), "combined")
        self.assertEqual(captures(run(engine, small_motion_frames(10))), [])


if __name__ == "__main__":
    unittest.main()
