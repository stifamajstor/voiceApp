import copy
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import wave
import sys

import benchmark as b


class ScoringTests(unittest.TestCase):
    def clip(self, reference="Open VoiceApp at 6.1 and do not delete."):
        return {"reference": reference, "targets": ["VoiceApp", "6.1"], "protected": ["not", "6.1"], "tags": []}

    def test_hand_scored_substitution_deletion_and_insertion(self):
        events = b.alignment("one two three", "one four five three six")
        self.assertEqual(len(events), 3)
        self.assertEqual(len(b.alignment("one two three", "one three")), 1)
        self.assertEqual(b.alignment("Čuvaj Željka", "čuvaj ŽELJKA"), [])

    def test_wrong_term_changes_error_and_exact_hits(self):
        clip = self.clip()
        correct = clip["reference"]
        wrong = correct.replace("VoiceApp", "Voice app")
        score = b.score(clip, wrong, correct)
        self.assertEqual(score["raw_errors"], 2)
        self.assertEqual(score["corrected_errors"], 0)
        self.assertEqual(score["raw_target_hits"], 1)
        self.assertEqual(score["corrected_target_hits"], 2)
        self.assertEqual(score["false_replacements"], 0)

    def test_negation_number_and_false_insertions_are_counted(self):
        clip = self.clip()
        raw = clip["reference"]
        final = raw.replace("not ", "").replace("6.1", "61") + " Mac Mac"
        score = b.score(clip, raw, final)
        self.assertEqual(score["false_replacements"], 4)
        self.assertEqual(score["protected_failures"], 2)
        self.assertEqual(score["last_word_errors"], 1)

    def test_exact_terms_are_case_sensitive_and_not_substrings(self):
        self.assertEqual(b.literal_count("VoiceApp voiceapp OtherVoiceApp VoiceApp", "VoiceApp"), 2)
        self.assertNotEqual(b.words("6.1"), b.words("61"))
        self.assertNotEqual(b.words("1.2.3"), b.words("1 2 3"))

    def test_empty_transcript_is_a_complete_deletion(self):
        clip = self.clip()
        score = b.score(clip, "", "")
        self.assertEqual(score["raw_errors"], len(b.words(clip["reference"])))
        self.assertEqual(score["empty_transcripts"], 1)

    def test_unchanged_control_and_repeated_target_counts(self):
        clip = {"reference": "Mac Mac", "targets": ["Mac"], "protected": [], "tags": ["unchanged"]}
        score = b.score(clip, "Mac Mac", "Mac max")
        self.assertEqual(score["target_total"], 2)
        self.assertEqual(score["corrected_target_hits"], 1)
        self.assertEqual(score["changed_controls"], 1)

    def test_nearest_rank_p95_and_median(self):
        stats = b.distribution(list(range(1, 21)))
        self.assertEqual(stats, {"n": 20, "median": 10.5, "p95": 19, "min": 1, "max": 20})
        for value in (float("nan"), float("inf"), -1):
            with self.assertRaises(b.BenchmarkError):
                b.distribution([value])


class CorpusTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        with wave.open(str(self.root / "clip.wav"), "wb") as wav:
            wav.setparams((1, 2, 16000, 0, "NONE", "none"))
            wav.writeframes(bytes(32000))
        self.data = {"version": 1, "dictionary": [], "clips": [{"id": "control", "audio": "clip.wav",
                     "reference": "Keep this word", "transcript": "Keep this word", "language": "en",
                     "condition": "clean", "targets": [], "protected": [], "tags": ["unchanged"]}]}

    def load(self, data=None):
        path = self.root / "manifest.json"
        path.write_text(json.dumps(self.data if data is None else data))
        return b.load_manifest(path, "replay")

    def saved(self, manifest):
        return {"version": 1, "engine": "replay", "context": {}, "scoring": b.SCORING,
                "corpus_digest": b.digest(manifest), "runs": [{"variant": "baseline", "output": {
                    "buildMode": "release",
                    "rows": [{"id": "control", "raw": "Keep this word", "corrected": "Keep this word",
                              "dictionaryMS": 1, "pipelineMS": 1, "timedOut": False, "converged": True,
                              "residentBytes": 10}], "residentBeforeLoad": 1, "residentAfterLoad": 10}}]}

    def test_empty_set_missing_reference_missing_clip_and_duplicate_fail(self):
        variants = []
        empty = copy.deepcopy(self.data)
        empty["clips"] = []
        variants.append(empty)
        for key, value in (("reference", ""), ("audio", "missing.wav"), ("targets", ["absent"])):
            data = copy.deepcopy(self.data)
            data["clips"][0][key] = value
            variants.append(data)
        duplicate = copy.deepcopy(self.data)
        duplicate["clips"] *= 2
        variants.append(duplicate)
        for data in variants:
            with self.assertRaises(b.BenchmarkError):
                self.load(data)

    def test_saved_outputs_rescore_identically_and_cannot_omit_a_row(self):
        manifest = self.load()
        saved = self.saved(manifest)
        self.assertEqual(b.aggregate(manifest, saved), b.aggregate(manifest, json.loads(json.dumps(saved))))
        saved["runs"][0]["output"]["rows"] = []
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(manifest, saved)

    def test_corpus_description_cannot_echo_private_manifest_notes(self):
        manifest = self.load()
        saved = self.saved(manifest)
        saved["context"]["corpus"] = "PRIVATE_SYNTHETIC_PROVENANCE"
        result = b.aggregate(manifest, saved)
        self.assertNotIn("PRIVATE_SYNTHETIC_PROVENANCE", json.dumps(result))

    def test_missing_and_duplicate_repetitions_do_not_score(self):
        manifest = self.load()
        saved = self.saved(manifest)
        saved["context"]["repeats_per_variant"] = 2
        saved["runs"][0]["repeat"] = 0
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(manifest, saved)
        saved["runs"] *= 2
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(manifest, saved)

    def test_changed_audio_invalidates_saved_outputs(self):
        manifest = self.load()
        saved = self.saved(manifest)
        with (self.root / "clip.wav").open("ab") as out:
            out.write(b"changed")
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(self.load(), saved)

    def test_private_artifacts_refuse_git_and_existing_files(self):
        with self.assertRaises(b.BenchmarkError):
            b.private_destination(b.ROOT / "private.json")
        path = self.root / "private.json"
        b.write_private(path, {"synthetic": True})
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        with self.assertRaises(b.BenchmarkError):
            b.write_private(path, {})

    def test_child_failure_is_never_scored(self):
        with self.assertRaises(b.BenchmarkError):
            b.offline(["/usr/bin/false"], timeout=2)

    def test_network_is_denied_to_worker_processes(self):
        script = """import socket, sys
try:
    socket.socket().bind(('127.0.0.1', 0))
except PermissionError:
    sys.exit(0)
sys.exit(3)
"""
        b.offline([sys.executable, "-c", script], timeout=5)

    def test_empty_inference_is_incomplete_and_has_no_recognition_timing_in_replay(self):
        manifest = self.load()
        saved = self.saved(manifest)
        saved["runs"][0]["output"]["rows"][0]["raw"] = ""
        saved["runs"][0]["output"]["rows"][0]["corrected"] = ""
        result = b.aggregate(manifest, saved)
        self.assertEqual(result["status"], "incomplete")
        self.assertEqual(result["failed_transcriptions"], 1)
        self.assertFalse(any("recognitionMS" in key for key in result["timings_ms"]))

    def test_paired_comparison_reports_no_gain_below_noise(self):
        manifest = self.load()
        saved = self.saved(manifest)
        saved["runs"] = []
        for repeat in range(5):
            for variant in ("baseline", "silence_warmup"):
                run = self.saved(manifest)["runs"][0]
                run.update(variant=variant, repeat=repeat)
                row = run["output"]["rows"][0]
                row["pipelineMS"] = 10 + repeat - (0.1 if variant == "silence_warmup" else 0)
                saved["runs"].append(run)
        comparison = b.aggregate(manifest, saved)["warmup_comparison"]["first/short"]
        self.assertEqual(comparison["paired_runs"], 5)
        self.assertFalse(comparison["gain_exceeds_baseline_spread"])

    def test_debug_worker_and_skipped_ctc_cannot_count_as_success(self):
        manifest = self.load()
        saved = self.saved(manifest)
        saved["runs"][0]["output"]["buildMode"] = "debug"
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(manifest, saved)
        saved = self.saved(manifest)
        saved["context"]["ctc_model"] = "synthetic-check"
        with self.assertRaises(b.BenchmarkError):
            b.aggregate(manifest, saved)

    def test_cli_failure_has_no_transcript_and_no_valid_aggregate(self):
        self.data["clips"][0]["reference"] = "PRIVATE_SYNTHETIC_SENTINEL"
        self.load()
        command = [sys.executable, str(b.ROOT / "Benchmarks/benchmark.py"), "run", "--engine", "replay",
                   "--manifest", str(self.root / "manifest.json"), "--worker", "/usr/bin/false", "--repeats", "1"]
        result = subprocess.run(command, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertEqual(json.loads(result.stderr)["failed_runs"], 1)
        self.assertNotIn("PRIVATE_SYNTHETIC_SENTINEL", result.stderr)

    def test_cli_empty_transcription_exits_incomplete(self):
        manifest = self.load()
        saved = self.saved(manifest)
        row = saved["runs"][0]["output"]["rows"][0]
        row["raw"] = row["corrected"] = ""
        outputs = self.root / "outputs.json"
        outputs.write_text(json.dumps(saved))
        result = subprocess.run([sys.executable, str(b.ROOT / "Benchmarks/benchmark.py"), "rescore",
                                 "--manifest", str(self.root / "manifest.json"), "--outputs", str(outputs)],
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(json.loads(result.stdout)["status"], "incomplete")


if __name__ == "__main__":
    unittest.main()
