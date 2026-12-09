import json
import tempfile
import unittest
from pathlib import Path

from trigger import ROI, ConfigError, TriggerConfig, load_config
from trigger.config import deep_merge


class ConfigTests(unittest.TestCase):
    def test_defaults_file_loads(self):
        cfg = load_config()
        self.assertEqual(cfg.mode, "combined")
        self.assertGreater(cfg.cooldown_seconds, 0)
        self.assertGreaterEqual(cfg.fallback_cooldown_seconds, cfg.cooldown_seconds)
        self.assertTrue(0 < cfg.detection.confidence_threshold <= 1)
        self.assertGreaterEqual(cfg.detection.run_every_n_frames, 1)
        self.assertGreater(len(cfg.rois), 0)
        self.assertLess(cfg.motion.min_motion_ratio, cfg.motion.strong_motion_ratio)

    def test_overrides_are_deep_merged(self):
        cfg = load_config(overrides={"motion": {"pixel_diff_threshold": 40}, "cooldown_seconds": 1.0})
        self.assertEqual(cfg.motion.pixel_diff_threshold, 40)
        self.assertEqual(cfg.motion.blur_kernel, load_config().motion.blur_kernel)  # untouched sibling
        self.assertEqual(cfg.cooldown_seconds, 1.0)

    def test_lists_replace(self):
        merged = deep_merge({"rois": [1, 2], "a": {"b": 1}}, {"rois": [3]})
        self.assertEqual(merged, {"rois": [3], "a": {"b": 1}})

    def test_unknown_key_rejected(self):
        with self.assertRaises(ConfigError):
            load_config(overrides={"motion": {"min_motoin_ratio": 0.1}})
        with self.assertRaises(ConfigError):
            load_config(overrides={"coldown": 1})

    def test_invalid_values_rejected(self):
        bad = [
            {"mode": "fast"},
            {"cooldown_seconds": -1},
            {"motion": {"blur_kernel": 4}},
            {"motion": {"min_motion_ratio": 0.5, "strong_motion_ratio": 0.1}},
            {"detection": {"confidence_threshold": 1.5}},
            {"detection": {"run_every_n_frames": 0}},
            {"detection": {"trigger_labels": []}},
            {"model": {"backend": "tensorrt"}},
            {"rois": []},
            {"rois": [{"name": "a", "x": 0.8, "y": 0, "width": 0.5, "height": 0.5}]},
            {"rois": [{"name": "a", "x": 0, "y": 0, "width": .1, "height": .1},
                      {"name": "a", "x": .5, "y": 0, "width": .1, "height": .1}]},
        ]
        for override in bad:
            with self.subTest(override=override), self.assertRaises(ConfigError):
                load_config(overrides=override)

    def test_comment_keys_ignored_and_custom_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "c.json"
            path.write_text(json.dumps({"_doc": "x", "motion": {"_doc": "y"}, "cooldown_seconds": 3}), encoding="utf-8")
            cfg = load_config(path)
        self.assertEqual(cfg.cooldown_seconds, 3.0)

    def test_missing_file(self):
        with self.assertRaises(ConfigError):
            load_config("does/not/exist.json")

    def test_dataclass_validation(self):
        with self.assertRaises(ConfigError):
            TriggerConfig(mode="nope")
        self.assertEqual(TriggerConfig(rois=(ROI("r", 0, 0, 1, 1),)).roi("r").width, 1)


if __name__ == "__main__":
    unittest.main()
