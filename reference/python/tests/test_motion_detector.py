import unittest

import cv2
import numpy as np

from trigger import ROI, MotionDetector
from helpers import blank, with_square

ROIS = (ROI("right", 0.5, 0.0, 0.5, 0.5), ROI("left", 0.0, 0.0, 0.4, 0.5))


class MotionDetectorTests(unittest.TestCase):
    def setUp(self):
        self.md = MotionDetector(ROIS, width=320, height=180, blur_kernel=5, pixel_diff_threshold=25)

    def test_first_frame_is_warmup(self):
        r = self.md.update(blank())
        self.assertFalse(r.warmed_up)
        self.assertEqual(r.global_ratio, 0.0)
        self.assertEqual(set(r.roi_ratios), {"right", "left"})

    def test_static_scene_has_no_motion(self):
        for _ in range(5):
            r = self.md.update(blank())
        self.assertTrue(r.warmed_up)
        self.assertEqual(r.global_ratio, 0.0)
        self.assertEqual(r.strongest_roi()[1], 0.0)

    def test_sensor_noise_is_ignored(self):
        rng = np.random.default_rng(1)
        for _ in range(6):
            noisy = np.clip(blank().astype(np.int16) + rng.integers(-6, 7, (180, 320, 3)), 0, 255).astype(np.uint8)
            r = self.md.update(noisy)
        self.assertLess(r.global_ratio, 0.001)

    def test_motion_is_attributed_to_the_right_roi(self):
        self.md.update(with_square(200, 30))
        r = self.md.update(with_square(240, 30))
        self.assertGreater(r.roi_ratios["right"], 0.01)
        self.assertEqual(r.roi_ratios["left"], 0.0)
        self.assertEqual(r.strongest_roi()[0], "right")
        self.assertEqual(r.rois_above(0.001), ["right"])

    def test_motion_outside_rois(self):
        self.md.update(with_square(150, 140))
        r = self.md.update(with_square(180, 140))  # bottom half: no ROI there
        self.assertGreater(r.global_ratio, 0.0)
        self.assertEqual(max(r.roi_ratios.values()), 0.0)

    def test_resolution_independent(self):
        big = np.full((720, 1280, 3), 80, np.uint8)
        a, b = big.copy(), big.copy()
        a[120:200, 800:880] = 255   # right ROI area in 1280x720 coordinates
        b[120:200, 960:1040] = 255
        self.md.update(a)
        r = self.md.update(b)
        self.assertGreater(r.roi_ratios["right"], 0.01)
        self.assertEqual(r.roi_ratios["left"], 0.0)

    def test_accepts_gray_and_bgra(self):
        gray1, gray2 = blank()[:, :, 0], with_square(200, 30)[:, :, 0]
        self.md.update(gray1)
        self.assertGreater(self.md.update(gray2).global_ratio, 0)
        self.md.reset()
        self.md.update(cv2.cvtColor(blank(), cv2.COLOR_BGR2BGRA))
        self.assertGreater(self.md.update(cv2.cvtColor(with_square(200, 30), cv2.COLOR_BGR2BGRA)).global_ratio, 0)

    def test_reset_and_invalid_input(self):
        self.md.update(blank())
        self.md.reset()
        self.assertFalse(self.md.update(blank()).warmed_up)
        with self.assertRaises(ValueError):
            self.md.update(np.zeros((0, 0), np.uint8))
        with self.assertRaises(ValueError):
            MotionDetector([])


if __name__ == "__main__":
    unittest.main()
