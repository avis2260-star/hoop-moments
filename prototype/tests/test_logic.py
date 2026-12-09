"""Model-free tests: jersey colours, pose cues, scoring, moment selection, player linking."""

import unittest

import cv2
import numpy as np

from moments import features as F
from moments import teams as T
from moments.picking import select_moments
from moments.scoring import Scored, score_frames


def person_kps(x=100.0, y_top=100.0, h=200.0, arms_up=False, lift=0.0):
    """Upright COCO-17 skeleton inside a box of height h; `lift` raises the whole body (jump)."""
    k = np.zeros((17, 3))
    y = lambda frac: y_top + frac * h - lift
    pts = {F.NOSE: (x, y(0.08)), F.L_SHO: (x - 20, y(0.22)), F.R_SHO: (x + 20, y(0.22)),
           F.L_ELB: (x - 25, y(0.35)), F.R_ELB: (x + 25, y(0.35)),
           F.L_WRI: (x - 25, y(0.02) if arms_up else y(0.48)), F.R_WRI: (x + 25, y(0.0) if arms_up else y(0.48)),
           F.L_HIP: (x - 15, y(0.52)), F.R_HIP: (x + 15, y(0.52)), F.L_KNEE: (x - 15, y(0.75)), F.R_KNEE: (x + 15, y(0.75)),
           F.L_ANK: (x - 15, y(0.97)), F.R_ANK: (x + 15, y(0.97))}
    for i, (px, py) in pts.items():
        k[i] = (px, py, 0.9)
    return k


def det(tid, x, h=200.0, arms=False, lift=0.0, jersey=(60, 50, 60), y_top=100.0):
    k = person_kps(x, y_top, h, arms, lift)
    return {"id": tid, "b": [x - 40, y_top - lift, x + 40, y_top + h - lift], "c": 0.9, "k": k.tolist(),
            "j": list(jersey), "s": 100.0, "in": True}


class ColourTests(unittest.TestCase):
    def test_hex_lab_roundtrip(self):
        for hx in ("#f05121", "#202020", "#ffffff", "#1050c0"):
            self.assertLess(F.delta_e(F.hex_to_lab(F.cie_to_hex(F.hex_to_lab(hx))), F.hex_to_lab(hx)), 2.0)

    def test_jersey_colour_from_torso(self):
        frame = np.full((400, 300, 3), (180, 180, 180), np.uint8)
        k = person_kps(150, 100, 200)
        quad = k[[F.L_SHO, F.R_SHO, F.R_HIP, F.L_HIP], :2].astype(np.int32)
        cv2.fillPoly(frame, [quad], (33, 81, 240))  # BGR of #f05121
        lab = F.jersey_lab(frame, np.array([110, 100, 190, 300]), k)
        self.assertLess(F.delta_e(lab, F.hex_to_lab("#f05121")), 5)

    def test_numbers_and_shadow_do_not_hide_shirt_colour(self):
        frame = np.full((400, 300, 3), (180, 180, 180), np.uint8)
        k = person_kps(150, 100, 200)
        quad = k[[F.L_SHO, F.R_SHO, F.R_HIP, F.L_HIP], :2].astype(np.int32)
        cv2.fillPoly(frame, [quad], (27, 53, 117))                        # GoPro rendering of the orange shirt
        cv2.rectangle(frame, (144, 160), (156, 174), (240, 240, 240), -1)  # white number
        cv2.rectangle(frame, (150, 180), (165, 192), (10, 10, 10), -1)     # shadow
        lab = F.jersey_lab(frame, np.array([110, 100, 190, 300]), k)
        self.assertLess(F.team_distance(lab, F.hex_to_lab("#f05121")), 12)    # nominal orange still matches by hue
        self.assertGreater(F.team_distance(lab, F.hex_to_lab("#151515")), 30)

    def test_team_distance_separates_kits(self):
        orange, black, white = F.hex_to_lab("#f05121"), F.hex_to_lab("#151515"), F.hex_to_lab("#f0f0f0")
        dark_orange, grey_black, blue = F.hex_to_lab("#753519"), F.hex_to_lab("#2c2e35"), F.hex_to_lab("#1f4fa0")
        self.assertLess(F.team_distance(dark_orange, orange), 10)
        self.assertLess(F.team_distance(grey_black, black), 25)
        self.assertGreater(F.team_distance(black, orange), 25)
        self.assertGreater(F.team_distance(blue, orange), 50)
        self.assertGreater(F.team_distance(white, black), 25)

    def test_track_team_majority(self):
        orange, black = F.hex_to_lab("#f05121"), F.hex_to_lab("#151515")
        frames = [{"t": i * 0.1, "p": [det(1, 100, jersey=orange), det(2, 300, jersey=black)], "ball": []} for i in range(10)]
        frames[0]["p"][0]["j"] = list(black)  # one bad sample does not flip the track
        self.assertEqual(T.track_teams(frames, [orange, black]), {1: 0, 2: 1})


class PoseCueTests(unittest.TestCase):
    def test_arms_up(self):
        self.assertEqual(F.arms_up(person_kps(), 200), 0.0)
        self.assertGreater(F.arms_up(person_kps(arms_up=True), 200), 0.6)

    def test_jump_scores_higher_than_standing(self):
        frames = []
        for i in range(30):
            lift = 30.0 if 14 <= i <= 16 else 0.0
            frames.append({"t": i * 0.1, "p": [det(1, 100, lift=lift)], "ball": []})
        scored = {round(s.t, 1): s for s in score_frames(frames)}
        self.assertGreater(scored[1.5].cues["jump"], 0.8)
        self.assertLess(scored[0.5].cues["jump"], 0.1)
        self.assertGreater(scored[1.5].score, scored[0.5].score * 2)

    def test_walking_toward_camera_is_not_a_jump(self):
        # feet move up the image but the player also gets smaller -> depth motion, not a jump
        frames = [{"t": i * 0.1, "p": [det(1, 100, h=200 - 4 * i, y_top=100 - 3 * i)], "ball": []} for i in range(30)]
        self.assertTrue(all(s.cues["jump"] < 0.3 for s in score_frames(frames)))

    def test_ball_near_hands(self):
        d = det(1, 100, arms=True)
        frames = [{"t": i * 0.1, "p": [dict(d)], "ball": [[115, 90, 135, 110, 0.6]]} for i in range(10)]
        self.assertTrue(all(s.cues["ball"] > 0.8 for s in score_frames(frames)))

    def test_off_court_people_ignored(self):
        d = det(1, 100, arms=True)
        d["in"] = False
        self.assertEqual(score_frames([{"t": 0, "p": [d], "ball": []}]), [])


def scored(t, score, track=1):
    return Scored(t, track, [0, 0, 10, 10], score, score, 1.0, {"jump": score, "arms": 0, "speed": 0, "ball": 0})


class SelectionTests(unittest.TestCase):
    def test_min_gap_keeps_one_per_window(self):
        items = [scored(10.0, 0.9), scored(10.5, 0.95), scored(11.0, 0.8), scored(20.0, 0.7)]
        self.assertEqual([m.t for m in select_moments(items, 10, min_gap=2.5)], [10.5, 20.0])

    def test_count_and_threshold(self):
        items = [scored(i * 5.0, 0.3 + (i % 7) / 10, track=i) for i in range(100)]
        ms = select_moments(items, 20, min_score=0.5)
        self.assertEqual(len(ms), 20)
        self.assertTrue(all(m.score >= 0.5 for m in ms))
        self.assertEqual([m.t for m in ms], sorted(m.t for m in ms))

    def test_spread_over_the_game(self):
        # first 5 minutes are full of great moments; the rest only decent ones
        items = [scored(i * 3.0, 0.95, track=i) for i in range(100)] + \
                [scored(300 + i * 10.0, 0.5, track=1000 + i) for i in range(300)]
        ms = select_moments(items, 40, segment_seconds=300)
        self.assertEqual(len(ms), 40)
        # 11 segments -> at most ceil(40 / 11 * 2.5) = 10 from the first 5 minutes, although 100 are better
        self.assertEqual(sum(1 for m in ms if m.t < 300), 10)

    def test_exclude_ranges_and_per_track_cap(self):
        items = [scored(i * 3.0, 0.9, track=7) for i in range(50)]
        self.assertTrue(all(not (0 <= m.t <= 60) for m in select_moments(items, 50, exclude=[(0, 60)])))
        self.assertEqual(len(select_moments(items, 50, per_track=3)), 3)


class PlayerLinkTests(unittest.TestCase):
    def test_links_broken_track_of_same_player(self):
        orange = F.hex_to_lab("#f05121")
        frames = []
        for i in range(60):
            t = i * 0.1
            p = []
            if i < 25:
                p.append(det(1, 100 + i, jersey=orange))      # chosen player, track 1
            elif i > 30:
                p.append(det(5, 130 + i, jersey=orange))      # same player re-detected as track 5
            p.append(det(9, 600, jersey=orange))              # teammate far away (never linked)
            frames.append({"t": t, "p": p, "ball": []})
        teams = T.track_teams(frames, [orange])
        self.assertEqual(T.link_player(frames, {1}, teams), {1, 5})


if __name__ == "__main__":
    unittest.main()
