#!/usr/bin/env python3
"""Offline dictation measurements. Stdout contains aggregates, never transcripts."""

import argparse
import array
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys
import tempfile
import unicodedata
import wave

ROOT = Path(__file__).resolve().parents[1]
POLICY = "(version 1) (allow default) (deny network*)"
SCORING = "nfc-casefold-word-v1; literal-case-sensitive-term-v1; aligned-new-errors-v1"


SYNTHETIC_CORPUS = "Synthetic macOS say; Samantha/Anna/Lana at 175 wpm; white noise 10 dB SNR; v1"


def corpus_label(label):
    # A custom manifest's free-form notes may contain dictated or identifying text.
    return SYNTHETIC_CORPUS if label == SYNTHETIC_CORPUS else "operator-supplied local corpus"


class BenchmarkError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise BenchmarkError(message)


def words(text):
    text = unicodedata.normalize("NFC", text).casefold()
    # Keep decimals, versions, identifiers, apostrophes, and hyphenated words intact.
    return re.findall(r"[^\W_]+(?:[.,_'’+#-][^\W_]+)*", text, re.UNICODE)


def alignment(reference, hypothesis):
    """Return edit events anchored to reference positions; substitution wins ties."""
    ref, hyp = words(reference), words(hypothesis)
    require(len(ref) <= 2000 and len(hyp) <= 2000, "Text exceeds the 2000-word scoring limit.")
    matrix = [list(range(len(hyp) + 1))]
    for i, a in enumerate(ref, 1):
        row = [i]
        for j, b in enumerate(hyp, 1):
            row.append(min(matrix[-1][j - 1] + (a != b), matrix[-1][j] + 1, row[-1] + 1))
        matrix.append(row)
    events = []
    i, j = len(ref), len(hyp)
    while i or j:
        if i and j and ref[i - 1] == hyp[j - 1] and matrix[i][j] == matrix[i - 1][j - 1]:
            i, j = i - 1, j - 1
        elif i and j and matrix[i][j] == matrix[i - 1][j - 1] + 1:
            events.append(("substitution", i - 1, hyp[j - 1]))
            i, j = i - 1, j - 1
        elif i and matrix[i][j] == matrix[i - 1][j] + 1:
            events.append(("deletion", i - 1, ""))
            i -= 1
        else:
            events.append(("insertion", i, hyp[j - 1]))
            j -= 1
    return events


def literal_count(text, term):
    return len(re.findall(r"(?<!\w)" + re.escape(unicodedata.normalize("NFC", term)) + r"(?!\w)",
                          unicodedata.normalize("NFC", text)))


def score(clip, raw, corrected):
    reference = clip["reference"]
    before = alignment(reference, raw)
    after = alignment(reference, corrected)
    # Multisets count repeated insertions independently.
    remaining = list(before)
    false = 0
    for event in after:
        if event in remaining:
            remaining.remove(event)
        else:
            false += 1
    targets = clip["targets"]
    expected = sum(literal_count(reference, term) for term in targets)
    hits = lambda text: sum(min(literal_count(reference, term), literal_count(text, term)) for term in targets)
    ref_words, raw_words, final_words = words(reference), words(raw), words(corrected)
    return {
        "reference_words": len(ref_words), "raw_errors": len(before), "corrected_errors": len(after),
        "target_total": expected, "raw_target_hits": hits(raw), "corrected_target_hits": hits(corrected),
        "false_replacements": false,
        "protected_failures": sum(literal_count(corrected, item) != literal_count(reference, item)
                                  for item in clip["protected"]),
        "raw_protected_failures": sum(literal_count(raw, item) != literal_count(reference, item)
                                      for item in clip["protected"]),
        "changed_controls": int("unchanged" in clip["tags"] and raw != corrected),
        "raw_first_word_errors": int(not raw_words or raw_words[0] != ref_words[0]),
        "raw_last_word_errors": int(not raw_words or raw_words[-1] != ref_words[-1]),
        "first_word_errors": int(not final_words or final_words[0] != ref_words[0]),
        "last_word_errors": int(not final_words or final_words[-1] != ref_words[-1]),
        "empty_transcripts": int(not raw_words),
    }


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False,
                                     separators=(",", ":")).encode()).hexdigest()


def read_json(path):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        raise BenchmarkError("Could not read the required JSON input.") from None


def load_manifest(path, engine=None):
    data = read_json(path)
    require(isinstance(data, dict) and data.get("version") == 1, "Expected a version 1 manifest.")
    clips = data.get("clips")
    require(isinstance(clips, list) and clips, "The clip set is empty.")
    require(isinstance(data.get("dictionary"), list), "The dictionary is missing.")
    seen = set()
    for index, clip in enumerate(clips):
        require(isinstance(clip, dict), "Invalid clip entry.")
        require(isinstance(clip.get("id"), str) and re.fullmatch(r"[a-zA-Z0-9_-]+", clip["id"]),
                f"Invalid clip identifier at entry {index}.")
        require(clip["id"] not in seen, "Duplicate clip identifier.")
        seen.add(clip["id"])
        require(clip.get("language") in ("en", "de", "hr"), "Expected language en, de, or hr.")
        require(clip.get("condition") in ("clean", "noisy"), "Expected clean or noisy condition.")
        require(isinstance(clip.get("reference"), str) and words(clip["reference"]),
                "A nonempty reference is required for every clip.")
        for key in ("targets", "protected", "tags"):
            require(isinstance(clip.get(key), list) and all(isinstance(s, str) and s for s in clip[key]),
                    f"Expected a string list for {key}.")
        require(len(set(clip["targets"])) == len(clip["targets"]), "Duplicate target.")
        require(all(literal_count(clip["reference"], s) > 0 for s in clip["targets"] + clip["protected"]),
                "An annotated term is absent from its reference.")
        if engine == "replay":
            require(isinstance(clip.get("transcript"), str), "Replay requires a saved transcript for every clip.")
        require(isinstance(clip.get("audio"), str) and clip["audio"], "Every clip requires a local audio file.")
        audio = (Path(path).resolve().parent / clip["audio"]).resolve()
        require(audio.is_file(), "A required clip file is missing.")
        try:
            with wave.open(str(audio), "rb") as wav:
                require((wav.getnchannels(), wav.getsampwidth(), wav.getframerate(), wav.getcomptype()) ==
                        (1, 2, 16000, "NONE"), "Clips must be 16 kHz mono PCM16 WAV.")
                require(0 < wav.getnframes() <= 16000 * 300, "Clip must contain 0 to 300 seconds of audio.")
                clip["duration_seconds"] = wav.getnframes() / 16000
        except (wave.Error, EOFError):
            raise BenchmarkError("A required WAV clip is invalid.") from None
        clip["audio"] = str(audio)
        clip["audio_sha256"] = hashlib.sha256(audio.read_bytes()).hexdigest()
    for term in data["dictionary"]:
        require(isinstance(term, dict) and isinstance(term.get("text"), str) and term["text"].strip(),
                "Invalid dictionary term.")
        require(isinstance(term.get("aliases"), list) and all(isinstance(a, str) for a in term["aliases"]),
                "Invalid dictionary aliases.")
    return data


def distribution(values):
    if not values:
        return None
    require(all(isinstance(x, (int, float)) and math.isfinite(x) and x >= 0 for x in values),
            "Invalid timing or memory measurement.")
    ordered = sorted(values)
    return {"n": len(values), "median": statistics.median(values),
            "p95": ordered[math.ceil(0.95 * len(values)) - 1], "min": ordered[0], "max": ordered[-1]}


def aggregate(manifest, saved):
    require(saved.get("version") == 1 and saved.get("corpus_digest") == digest(manifest),
            "Saved outputs do not match this corpus.")
    require(saved.get("scoring") == SCORING, "Saved outputs use different scoring rules.")
    clips = {c["id"]: c for c in manifest["clips"]}
    require(saved.get("runs"), "Saved outputs contain no runs.")
    context = dict(saved["context"])
    context["corpus"] = corpus_label(context.get("corpus"))
    repeats = context.get("repeats_per_variant")
    if repeats is not None:
        require(type(repeats) is int and 0 < repeats <= len(saved["runs"]), "Incomplete repetitions.")
        variants = {"baseline"}
        if context.get("compare_warmup", any(run["variant"] == "silence_warmup" for run in saved["runs"])):
            variants.add("silence_warmup")
        expected = {(variant, repeat) for variant in variants for repeat in range(repeats)}
        actual = [(run["variant"], run["repeat"]) for run in saved["runs"]]
        require(len(expected) == len(actual) and set(actual) == expected, "Missing or duplicate run.")
    groups, timings, resources = {}, {}, {}
    for run in saved["runs"]:
        require(run["output"].get("buildMode") == "release", "Measurements require a release worker.")
        variant = run["variant"]
        rows = run["output"]["rows"]
        require(len(rows) == len(clips) and {r["id"] for r in rows} == set(clips),
                "A run is missing, duplicating, or adding clip results.")
        for key in ("modelLoadMS", "warmupMS", "matcherBuildMS", "ctcLoadMS"):
            value = run["output"].get(key)
            if value is not None:
                timings.setdefault(f"{variant}/run/{key}", []).append(value)
        for key in ("residentBeforeLoad", "residentAfterLoad", "residentAfterCTCLoad"):
            value = run["output"].get(key)
            if value is not None:
                resources.setdefault(f"{variant}/{key}", []).append(value)
        for index, row in enumerate(rows):
            require(isinstance(row.get("raw"), str) and isinstance(row.get("corrected"), str),
                    "A transcription result is missing.")
            clip = clips[row["id"]]
            stats = score(clip, row["raw"], row["corrected"])
            stats["dictionary_timeouts"] = int(row["timedOut"])
            stats["dictionary_nonconverged"] = int(not row["converged"])
            term_names = [t["text"] for t in manifest["dictionary"]]
            def false_insertions(text):
                return sum(max(0, literal_count(text, term) - max(literal_count(clip["reference"], term),
                                                                literal_count(row["raw"], term))) for term in term_names)
            stats["false_term_insertions"] = false_insertions(row["corrected"])
            # The first clip is process-first inference, never a hardware/cache cold claim.
            phase = "first" if index == 0 else "warm"
            length = "short" if clip["duration_seconds"] < 10 else "long"
            group = f"{variant}/{clip['language']}/{clip['condition']}/{length}"
            total = groups.setdefault(group, {"samples": 0})
            total["samples"] += 1
            for key, value in stats.items():
                total[key] = total.get(key, 0) + value
            boosted_rows = row.get("boosting", [])
            expected_boosting = {"boost_default", "boost_conservative"} if saved["context"].get("ctc_model") else set()
            require(len(boosted_rows) == len(expected_boosting) and {v["name"] for v in boosted_rows} == expected_boosting,
                    "Missing or duplicated acoustic comparison outputs.")
            for boosted in boosted_rows:
                require(boosted["ctcFrames"] > 0, "The acoustic comparison did not run.")
                boost_stats = score(clip, row["raw"], boosted["text"])
                boost_stats["dictionary_timeouts"] = 0
                boost_stats["dictionary_nonconverged"] = 0
                boost_stats["false_term_insertions"] = false_insertions(boosted["text"])
                boost_group = f"{variant}+{boosted['name']}/{clip['language']}/{clip['condition']}/{length}"
                boost_total = groups.setdefault(boost_group, {"samples": 0})
                boost_total["samples"] += 1
                for key, value in boost_stats.items():
                    boost_total[key] = boost_total.get(key, 0) + value
                timings.setdefault(f"{variant}+{boosted['name']}/{phase}/{length}/boostingMS", []).append(boosted["milliseconds"])
            for key in ("recognitionMS", "dictionaryMS", "pipelineMS"):
                value = row.get(key)
                if key != "recognitionMS" or saved["engine"] != "replay":
                    require(value is not None, "A measured stage is missing.")
                if value is not None:
                    timings.setdefault(f"{variant}/{phase}/{length}/{key}", []).append(value)
            resources.setdefault(f"{variant}/residentBytes", []).append(row["residentBytes"])
    for total in groups.values():
        total["raw_wer"] = total["raw_errors"] / total["reference_words"]
        total["corrected_wer"] = total["corrected_errors"] / total["reference_words"]
    empty_count = sum(total["empty_transcripts"] for key, total in groups.items() if "+boost_" not in key)
    comparisons = {}
    variants = {r["variant"] for r in saved["runs"]}
    if variants == {"baseline", "silence_warmup"}:
        for phase in ("first", "warm"):
            for length in ("short", "long"):
                per_variant = {}
                for variant in sorted(variants):
                    values = {}
                    for run in saved["runs"]:
                        if run["variant"] != variant:
                            continue
                        rows = [r for i, r in enumerate(run["output"]["rows"])
                                if ("first" if i == 0 else "warm") == phase and
                                ("short" if clips[r["id"]]["duration_seconds"] < 10 else "long") == length]
                        if rows:
                            values[run["repeat"]] = statistics.median(r["pipelineMS"] for r in rows)
                    per_variant[variant] = values
                baseline, candidate = per_variant["baseline"], per_variant["silence_warmup"]
                require(baseline.keys() == candidate.keys(), "Unpaired comparison runs.")
                if not baseline:
                    continue
                deltas = [candidate[i] - baseline[i] for i in sorted(baseline)]
                spread = max(baseline.values()) - min(baseline.values())
                comparisons[f"{phase}/{length}"] = {
                    "paired_runs": len(deltas), "candidate_minus_baseline_ms": distribution_signed(deltas),
                    "baseline_run_median_spread_ms": spread,
                    "gain_exceeds_baseline_spread": -statistics.median(deltas) > spread,
                    "decision": "inconclusive until editor arrival, resource and p95 gates pass"}
    return {"version": 1, "status": "incomplete" if empty_count else "complete",
            "engine": saved["engine"], "context": context,
            "scoring": SCORING, "corpus_digest": saved["corpus_digest"], "runs": len(saved["runs"]),
            "failed_runs": 0, "failed_transcriptions": empty_count, "groups": groups,
            "timings_ms": {key: distribution(values) for key, values in sorted(timings.items())},
            "memory_bytes": {key: distribution(values) for key, values in sorted(resources.items())},
            "warmup_comparison": comparisons,
            "unmeasured": ["physical_key_release", "recorder_preparation", "cloud_correction", "paste_dispatch",
                           "editor_text_arrival", "microphone_release", "idle_cpu", "cancellation"],
            "inference_note": "Replay is scoring/dictionary evidence only." if saved["engine"] == "replay" else
                              "Process-first inference; OS and Core ML caches are not flushed."}


def distribution_signed(values):
    ordered = sorted(values)
    return {"median": statistics.median(values), "min": ordered[0], "max": ordered[-1]}


def private_destination(path):
    path = Path(path).expanduser().resolve()
    require(not path.exists(), "The output destination already exists; choose a fresh path.")
    require(not path.is_relative_to(ROOT), "Private artifacts must be outside this Git checkout.")
    require(not any((p / ".git").exists() for p in (path.parent, *path.parents)),
            "Private artifacts must be outside Git worktrees.")
    return path


def write_private(path, value):
    path = private_destination(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as out:
        json.dump(value, out, ensure_ascii=False, sort_keys=True)
        out.write("\n")


def offline(command, **kwargs):
    try:
        result = subprocess.run(["/usr/bin/sandbox-exec", "-p", POLICY, *command],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kwargs)
    except (OSError, subprocess.TimeoutExpired):
        raise BenchmarkError("An offline subprocess failed or timed out; no result was scored.") from None
    require(result.returncode == 0, "An offline subprocess failed; no result was scored.")


def run_worker(manifest, args, warmup):
    with tempfile.TemporaryDirectory(prefix="voiceapp-benchmark-") as temp:
        clips = []
        ordered = list(manifest["clips"])
        first = next((i for i, c in enumerate(ordered)
                      if ("short" if c["duration_seconds"] < 10 else "long") == args.first_length), None)
        require(first is not None, "No clip matches --first-length.")
        ordered.insert(0, ordered.pop(first))
        for i, clip in enumerate(ordered):
            with wave.open(clip["audio"], "rb") as wav:
                raw = wav.readframes(wav.getnframes())
                require(len(raw) == wav.getnframes() * 2, "A WAV clip is truncated.")
                pcm = array.array("h", raw)
            if sys.byteorder != "little":
                pcm.byteswap()
            samples = array.array("f", (x / 32768 for x in pcm))
            if sys.byteorder != "little":
                samples.byteswap()
            path = Path(temp) / f"{i}.f32"
            path.write_bytes(samples.tobytes())
            os.chmod(path, 0o600)
            clips.append({"id": clip["id"], "audio": str(path), "transcript": clip.get("transcript")})
        job = {"engine": args.engine, "modelDirectory": args.model_dir, "ctcDirectory": args.ctc_model_dir, "warmup": warmup,
               "terms": manifest["dictionary"], "clips": clips}
        job_path, output_path = Path(temp) / "job.json", Path(temp) / "output.json"
        job_path.write_text(json.dumps(job))
        os.chmod(job_path, 0o600)
        offline([str(Path(args.worker).resolve()), str(job_path), str(output_path)], timeout=args.timeout,
                env={**os.environ, "OS_ACTIVITY_MODE": "disable"})
        return read_json(output_path)


def command_run(args):
    manifest = load_manifest(args.manifest, args.engine)
    require(args.repeats >= 1, "At least one repetition is required.")
    require(args.engine != "parakeet" or args.model_dir, "Parakeet requires --model-dir; downloads are disabled.")
    require(args.engine != "replay" or not args.compare_warmup, "Warm-up comparisons require inference.")
    require(not args.ctc_model_dir or (args.engine == "parakeet" and not args.compare_warmup),
            "Acoustic comparison requires Parakeet and a separate run from the warm-up comparison.")
    if args.save_outputs:
        private_destination(args.save_outputs)
    require(Path(args.worker).is_file(), "Build DictationBenchmarkWorker in release mode first.")
    cpu_model = subprocess.check_output(["/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    memory = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"], text=True).strip())
    pins = read_json(ROOT / "Package.resolved")["pins"]
    context = {"machine": platform.machine(), "os": platform.platform(), "cpu_count": os.cpu_count(),
               "cpu_model": cpu_model, "physical_memory_bytes": memory,
               "dependencies": {p["identity"]: p["state"] for p in pins if p["identity"] in ("fluidaudio", "grdb.swift")},
               "load_average_at_start": os.getloadavg(), "build": "release (worker verified)",
               "worker_sha256": hashlib.sha256(Path(args.worker).read_bytes()).hexdigest(),
               "benchmark_source_digest": digest({str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                                                   for p in (ROOT / "Benchmarks").rglob("*")
                                                   if p.is_file() and p.suffix in (".py", ".swift")}),
               "dictionary_digest": digest(manifest["dictionary"]),
               "model": Path(args.model_dir).name if args.model_dir else "saved synthetic transcripts",
               "ctc_model": Path(args.ctc_model_dir).name if args.ctc_model_dir else None,
               "settings": {"parakeet_version": "v3", "compute": "FluidAudio defaults, CPU/ANE",
                            "warmup": "one second silence in candidate only", "sample_rate": 16000,
                            "boosting": "library defaults vs rescue disabled and minSimilarity 0.85; shared CTC inference",
                            "dictionary_budget": "production default", "cloud": "disabled",
                            "first_clip_length": args.first_length},
               "corpus": corpus_label(manifest.get("provenance")), "compare_warmup": args.compare_warmup,
               "unique_clips": len(manifest["clips"]), "repeats_per_variant": args.repeats}
    saved = {"version": 1, "engine": args.engine, "context": context, "scoring": SCORING,
             "corpus_digest": digest(manifest), "runs": []}
    for repeat in range(args.repeats):
        variants = [False, True] if args.compare_warmup else [False]
        if repeat % 2:
            variants.reverse()
        for warmup in variants:
            output = run_worker(manifest, args, warmup)
            saved["runs"].append({"variant": "silence_warmup" if warmup else "baseline",
                                  "repeat": repeat, "output": output})
    result = aggregate(manifest, saved)
    if args.save_outputs:
        write_private(args.save_outputs, saved)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run")
    run.add_argument("--manifest", required=True)
    run.add_argument("--engine", choices=("replay", "parakeet"), required=True)
    run.add_argument("--model-dir")
    run.add_argument("--ctc-model-dir", help="Optional existing CTC 110M model for default/conservative boosting experiments.")
    run.add_argument("--worker", default=str(ROOT / ".build/release/DictationBenchmarkWorker"))
    run.add_argument("--repeats", type=int, default=5)
    run.add_argument("--compare-warmup", action="store_true")
    run.add_argument("--first-length", choices=("short", "long"), default="short")
    run.add_argument("--timeout", type=float, default=300)
    run.add_argument("--save-outputs", help="Explicit private transcript artifact outside Git, mode 0600.")
    rescore = commands.add_parser("rescore")
    rescore.add_argument("--manifest", required=True)
    rescore.add_argument("--outputs", required=True)
    args = parser.parse_args()
    try:
        if args.command == "run":
            result = command_run(args)
        else:
            result = aggregate(load_manifest(args.manifest), read_json(args.outputs))
        print(json.dumps(result, indent=2, sort_keys=True))
        return 2 if result["status"] == "incomplete" else 0
    except BenchmarkError as error:
        print(json.dumps({"status": "failed", "failed_runs": 1, "message": str(error)}), file=sys.stderr)
        return 1
    except (KeyError, TypeError, ValueError, OSError, AttributeError, OverflowError):
        # Do not echo input, paths, library diagnostics, or dictated content on failure.
        print(json.dumps({"status": "failed", "failed_runs": 1,
                          "message": "Benchmark input or execution failed; no aggregate is valid."}), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
