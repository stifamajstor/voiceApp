# Local dictation experiment, 28 December 2026

No production speed or correction change is justified by these runs. The benchmark works locally and detects deliberately wrong outputs. Synthetic speech is not evidence of accuracy on the operator's everyday speech.

## Reproduce

The implementation is commit `37fa21a`, based on `e26fe9b`. The worker binary SHA-256 is `6d6382be0f2cb0eec7f2041795f2716222023a51b9249978fa774d14580912c4`. These runs used an Apple M1 Pro, 10 CPU cores, 16 GiB RAM, macOS 26.6.2, Swift 6.2.3, release optimization, FluidAudio 0.17.4 at `21493f8dac5a97e65742e6ff26f42f164c2fda0f`, and GRDB 7.12.0. No models or dependencies were downloaded. Swift dependencies and binary artifacts were copied from existing local caches before the isolated build.

```sh
swift build -c release -j 2 --disable-automatic-resolution --skip-update --product DictationBenchmarkWorker
python3 -m unittest discover -s Benchmarks -p 'test_*.py'
python3 Benchmarks/fixtures.py --output /private/tmp/voiceapp-corpus-v1-20261227
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus-v1-20261227/manifest.json --engine replay --repeats 5 --save-outputs /private/tmp/voiceapp-results-20261228/replay-outputs.json
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus-v1-20261227/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --repeats 5 --compare-warmup --first-length short --save-outputs /private/tmp/voiceapp-results-20261228/parakeet-short-outputs.json
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus-v1-20261227/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --repeats 5 --compare-warmup --first-length long --save-outputs /private/tmp/voiceapp-results-20261228/parakeet-long-outputs.json
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus-v1-20261227/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --ctc-model-dir "$HOME/Library/Application Support/FluidAudio/Models/parakeet-ctc-110m-coreml" --repeats 5 --save-outputs /private/tmp/voiceapp-results-20261228/boosting-outputs.json
```

Choose fresh output paths for a rerun. The generator and transcript-saving options intentionally refuse to overwrite existing files. The original private artifacts remain at the paths above for local recheck. Only aggregate evidence belongs in Git.

The corpus has 36 synthetic clips, 12 per language, with 18 clean and 18 noisy clips, 30 short and 6 long. Durations range from 2.662 to 23.392 seconds. Every corpus pass has 576 reference words and 42 annotated target occurrences. Voices, noise generation, scoring, and exact measurement boundaries are defined in [README.md](README.md). Five repeats reuse the same 36 clips; they are not 180 independent speech samples.

## Scoring and dictionary checks

All 18 scoring/privacy/CLI tests passed. The release executable built and the worker type-check passed. A failed worker, missing clip, missing reference, and empty set exit with status 1 and no valid aggregate. Empty recognition exits with status 2 and reports deleted words. An actual network bind attempt from the worker sandbox is denied.

The real dictionary matcher recovered all 42 authored target occurrences in replay, starting from 18 raw target hits and 42 word errors per pass. The corrected output has no word errors, false substitutions, false term insertions, changed controls, or dictionary timeouts. This proves the configured aliases and scorer, not model accuracy.

Two rescoring commands on the same saved replay output produced byte-identical aggregate JSON, SHA-256 `14a898135d1765004ae9ea8a52046c222effe29917f82066ae01129cff7964d0`. Deliberately changing one corrected target added exactly one word error, removed one exact target hit, and added one false replacement. Input failures printed no transcript content.

Two complete five-pass replay commands also produced identical scores. Separate matcher snapshots demonstrate alias removal, editing, and addition on the same corpus: 18/42, 30/42, and 42/42 exact hits respectively, with zero new false edits or changed controls. The edited snapshot changes only VoiceApp's aliases to an unmatched phrase. These are isolated matcher configurations, not Settings interactions.

The actual Parakeet accuracy below uses a single corpus pass's counts. All five repetitions and both warm-up configurations produced identical raw text for each clip, including the long-first experiment.

| Language / condition | Raw WER | Current dictionary WER | Raw exact hits / 7 | Dictionary exact hits / 7 | New false word edits |
| --- | ---: | ---: | ---: | ---: | ---: |
| English / clean | 10.89% | 4.95% | 3 | 6 | 0 |
| English / noisy | 14.85% | 10.89% | 2 | 4 | 0 |
| German / clean | 12.37% | 10.31% | 2 | 3 | 0 |
| German / noisy | 15.46% | 11.34% | 1 | 3 | 0 |
| Croatian / clean | 36.67% | 36.67% | 0 | 0 | 0 |
| Croatian / noisy | 66.67% | 65.56% | 0 | 1 | 0 |

Current matching increased exact target hits from 8 to 17 of 42 on these model outputs. No unchanged controls changed, no protected-span failures were added, and no dictionary pass exhausted its production budget. Existing ASR errors remain, especially in the Croatian synthetic voice. Those errors do not establish which aliases or acoustic settings help human speech. No number normalization or new production aliases were added.

## Warm-up decision for #11

Do not adopt the one-second silence warm-up from this experiment. It did not beat baseline variation in either first-input length. No startup or recording behavior changed.

| First input | Baseline median / p95 | Warm-up median / p95 | Median paired candidate minus baseline | Baseline range |
| --- | ---: | ---: | ---: | ---: |
| Short | 115.70 / 328.05 ms | 125.37 / 356.34 ms | +9.68 ms | 108.36 to 328.05 ms |
| Long | 764.81 / 1131.74 ms | 508.09 / 867.71 ms | +76.66 ms | 390.98 to 1131.74 ms |

Each row has five alternating pairs. These are recognition-through-dictionary timings; they are not editor-arrival timings. With five samples, nearest-rank p95 is the maximum. The paired long-input result differs from the difference between marginal medians because pairwise differences retain the run pairing. Use the paired result when judging a candidate.

The short-first paired delta ranged from -237.34 to +159.41 ms, against a 219.69 ms baseline spread. The long-first paired delta ranged from -645.21 to +264.42 ms, against a 740.76 ms baseline spread. Neither gain exceeds its noise floor. Warm-up itself cost a median 105.98 ms in the short-first experiment, range 90.88 to 135.27 ms.

Recognition dominates the measured proxy. For warm long clips in the short-first baseline, recognition median/p95 was 500.57/983.39 ms, while dictionary median/p95 was 0.36/7.62 ms. The recognition stage needs investigation before dictionary micro-optimizations could materially change this proxy. Actual editor arrival remains unmeasured.

A separate one-second `sample` profile of a further Parakeet pass showed TDT decoding, Core ML/Espresso, and ANE frames, with no matcher frames in the sample. That profiled pass is excluded from all timing tables. It supports the measured stage attribution; it does not isolate a hardware throughput ceiling.

The host was busy with other Swift builds and system services. Load average at the first inference command was 27.85 on 10 cores. A separate one-second VM observation during the experiment recorded 31,921 swap-ins and 39,644 swap-outs at 16 KiB per page. The first model load took 80.12 seconds; the other baseline loads ranged from 0.546 to 0.709 seconds. The outlier is retained. The load's cause was not isolated. These measurements do not establish normal startup latency or a resource-safe speedup.

Recorder preparation and incremental transcription were not evaluated. Their acceptance requires capture lifecycle, first/last words, cancellation, microphone release, idle CPU, and a real editor. This isolated task excludes live app mutation and microphone capture. No idle-recording candidate was introduced.

## Acoustic boosting decision for #2

The default and conservative acoustic comparison is recorded separately from warm-up. Both share the same audio, raw Parakeet text, token timings, and successful CTC log probabilities. The current dictionary is the comparison baseline. No boosting option is added to VoiceApp.

Do not add acoustic boosting on this evidence. The library defaults introduce false edits in almost every unchanged control. The conservative settings match the current dictionary's target hits and word errors while adding hundreds of milliseconds. No production boosting option was added.

| Approach | Exact hits / 210 | WER | New false word edits | New false term insertions | Changed controls / 120 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Raw Parakeet | 40 | 25.35% | 0 | 0 | 0 |
| Current dictionary | 85 | 22.40% | 0 | 0 | 0 |
| Conservative acoustic boosting | 85 | 22.40% | 0 | 0 | 0 |
| Default acoustic boosting | 104 | 71.88% | 2009 | 1138 | 119 |

These are totals across five full passes, 180 clip evaluations and 210 target opportunities per approach. Default boosting produced different output text across repeats on 15 of 36 clips, despite identical raw Parakeet text. Conservative boosting was stable. Its minimum similarity was `0.85` with rescue disabled. Both variants used the library's size-dependent context-biasing weight and the same pre-tokenized four-term dictionary.

| Acoustic variant / clip length | Added median / p95 | Range | Count |
| --- | ---: | ---: | ---: |
| Conservative / warm short | 224.98 / 613.88 ms | 169.69 to 792.32 ms | 145 |
| Conservative / warm long | 467.09 / 723.22 ms | 234.71 to 865.01 ms | 30 |
| Default / warm short | 238.33 / 623.26 ms | 176.35 to 807.51 ms | 145 |
| Default / warm long | 534.95 / 801.47 ms | 286.32 to 915.68 ms | 30 |

The two variants share one successful CTC inference per clip. Each added time includes that inference and its own rescoring, with rescoring order alternated per clip. All 180 acoustic passes produced positive CTC frame counts, range 34 to 294. A skipped pass cannot produce these comparison results. Loading the CTC model, tokenizer, and rescorers cost a median 1.040 seconds, range 0.330 to 91.757 seconds; the first-load outlier is retained.

Resident memory immediately after CTC initialization increased by a median 6.72 MiB, range 4.70 to 10.14 MiB. This is a process-resident snapshot under severe host paging. It excludes Core ML service/accelerator memory, peak usage, and energy. It does not establish a total memory cost or satisfy the app's resource acceptance checks.

The default's additional 19 hits over current matching came with 1138 new false term insertions and altered 119 of 120 unchanged controls. The conservative variant added no hits. Neither meets the fixed sample's quality/cost gate. Human speech and other noise types remain untested.

## Remaining acceptance checks

| Issue | Remaining checklist work |
| --- | --- |
| #15 | Checklist items 1 to 3 have local synthetic evidence. Item 4's default privacy checks pass; an explicit safe-provider runner is not included and no provider test ran under this task's network-call restriction. Parent integration/recheck remains. Approved representative human clips are needed before treating synthetic accuracy as everyday dictation quality. |
| #11, checklist item 1 | Actual key-release, cloud-completion, paste-dispatch, and editor-arrival timestamps; controlled app cold/warm and short/long runs. This benchmark measures recognition and dictionary completion only. |
| #11, checklist item 2 | Recorder-preparation and incremental-transcription comparisons. Silence warm-up was measured and was not adopted. No idle-recording candidate was introduced. |
| #11, checklist item 3 | A candidate gain above baseline variation without a p95 regression, plus real first/last words, cancellation, peak/total memory, idle CPU, and microphone-release checks. No candidate passed; no production change was kept. |
| #11, checklist item 4 | Timings and the measured limiting stage are recorded. Keep the performance goal open for a decision. A Whisper regression run is also missing: no compiled Whisper weights were found in VoiceApp's model store, and downloads were prohibited. |
| #2, checklist item 1 | The clean/noisy English, German, and Croatian synthetic comparison is complete. Representative human mishearings are still needed before treating these gaps as everyday recognition defects. |
| #2, checklist item 2 | Demonstrate adding, editing, and deleting an alias in Settings affects the next dictation without relaunch. Matcher snapshots do not prove Settings behavior. No production alias or number rule was added. |
| #2, checklist item 3 | Actual release-to-paste comparison after integration. Existing production-budget matching passed the corpus without new false edits or timeouts. No new deterministic correction change was proposed. |
| #2, checklist item 4 | The local fixed-sample acoustic decision is no-go. Boosting remains absent from the app. A production boosting option needs new evidence and separate approval. |

No user recordings, network model calls, history-store reads, installed app changes, pushes, PRs, or issue edits were made.
