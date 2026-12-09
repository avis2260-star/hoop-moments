"""Optional ground truth for a replay: when the real events happened and which spans are breaks.

JSON format::

    {
      "events": [6.0, 15.5, 23.0],          # seconds — moments worth a capture (shot at rim, dunk...)
      "breaks": [[0, 4], [8, 14]],          # seconds — timeouts / pauses: ideally zero captures
      "tolerance_before": 1.5,              # a capture up to this long before an event counts
      "tolerance_after": 1.0                # ... or up to this long after it
    }
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Mapping


@dataclass(frozen=True)
class GroundTruth:
    events: tuple[float, ...] = ()
    breaks: tuple[tuple[float, float], ...] = ()
    tolerance_before: float = 1.5
    tolerance_after: float = 1.0

    def __post_init__(self) -> None:
        for start, end in self.breaks:
            if end < start:
                raise ValueError(f"break [{start}, {end}] ends before it starts")
        if self.tolerance_before < 0 or self.tolerance_after < 0:
            raise ValueError("tolerances must be >= 0")

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> "GroundTruth":
        return cls(
            events=tuple(sorted(float(t) for t in data.get("events", []))),
            breaks=tuple((float(s), float(e)) for s, e in data.get("breaks", [])),
            tolerance_before=float(data.get("tolerance_before", 1.5)),
            tolerance_after=float(data.get("tolerance_after", 1.0)),
        )

    @classmethod
    def load(cls, path: str | Path) -> "GroundTruth":
        with open(path, encoding="utf-8") as fh:
            return cls.from_dict(json.load(fh))

    def to_dict(self) -> dict:
        return {
            "events": list(self.events),
            "breaks": [list(b) for b in self.breaks],
            "tolerance_before": self.tolerance_before,
            "tolerance_after": self.tolerance_after,
        }

    def event_matches(self, event: float, capture: float) -> bool:
        return event - self.tolerance_before <= capture <= event + self.tolerance_after

    def in_break(self, t: float) -> bool:
        return any(s <= t <= e for s, e in self.breaks)
