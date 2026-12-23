"""The report's verdicts (Quest/objectaudio/measure.py), without a headset."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "objectaudio"))
from measure import evaluate, markdown  # noqa: E402


def run(seconds=1800, **changes):
    last = {"type": "summary", "uptimeMs": seconds * 1000, "seconds": seconds, "periodUs": 10666.7, "cbP50Us": 2000,
            "cbP99Us": 4000, "cbMaxUs": 9000, "xruns": 0, "underrunBlocks": 0, "decodeFailures": 0, "sources": 65,
            "droppedFrames": 0, "videoFrames": 43000, "disconnected": False, "thermalStatus": 0,
            "batteryPercent": 70, "startBatteryPercent": 90,
            "avOffset": {"frames": 43000, "meanMs": 3, "p1Ms": -8, "p99Ms": 12, "minMs": -30, "maxMs": 40}}
    last.update(changes)
    return [{"type": "config", "uptimeMs": 0, "batteryPercent": 90}, last]


def verdicts(records):
    return {key: value[0] for key, value in evaluate(records).items()}


class Verdicts(unittest.TestCase):
    def test_full_clean_run_passes(self):
        self.assertEqual(set(verdicts(run()).values()), {"PASS"})

    def test_short_run_passes_nothing(self):
        self.assertEqual(set(verdicts(run(seconds=120)).values()), {"NOT MEASURED"})

    def test_a_failure_shows_even_when_short(self):
        self.assertEqual(verdicts(run(seconds=120, xruns=1))["4 real time"], "FAIL")

    def test_each_limit(self):
        self.assertEqual(verdicts(run(cbP99Us=6000))["4 real time"], "FAIL")
        self.assertEqual(verdicts(run(droppedFrames=1))["4 real time"], "FAIL")
        self.assertEqual(verdicts(run(avOffset={"frames": 9, "meanMs": 25, "p1Ms": 21, "p99Ms": 30,
                                                "minMs": 21, "maxMs": 30}))["5 sync"], "FAIL")
        self.assertEqual(verdicts(run(thermalStatus=2))["7 thermals"], "FAIL")

    def test_interrupted_run(self):
        records = run() + [{"type": "paused", "uptimeMs": 1}]
        self.assertEqual(set(verdicts(records).values()), {"NOT MEASURED"})

    def test_error_and_report(self):
        records = [{"type": "config", "uptimeMs": 0}, {"type": "error", "uptimeMs": 1, "reason": "load failed"}]
        self.assertEqual(set(verdicts(records).values()), {"NOT MEASURED"})
        self.assertIn("load failed", markdown("device", [("main", records)]))


if __name__ == "__main__":
    unittest.main()
