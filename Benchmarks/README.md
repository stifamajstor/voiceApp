# Measure local dictation

Run the app's dictionary matcher and an existing Parakeet v3 model against a fixed local corpus. The benchmark never opens the microphone, starts VoiceApp, reads its database or preferences, calls a provider, or pastes text.

## Run a comparison

Use the existing pinned dependencies. These commands do not download speech models. A build on a fresh machine still needs its Swift package dependencies and binary artifacts prepared separately.

```sh
swift build -c release -j 2 --disable-automatic-resolution --product DictationBenchmarkWorker
python3 -m unittest discover -s Benchmarks -p 'test_*.py'
python3 Benchmarks/fixtures.py --output /private/tmp/voiceapp-corpus
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus/manifest.json --engine replay --repeats 5
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --repeats 5 --compare-warmup
```

The final command accepts any local manifest with reference text and 16 kHz mono PCM16 WAV clips. Use `--first-length long` in a separate run to measure a long first inference. The default chooses a short first clip. Runs alternate baseline/candidate order, then candidate/baseline order. Every run creates a fresh worker, loads the same model, and reuses it for subsequent clips. The candidate runs one second of synthetic silence after loading. Both use a new decoder state for every clip and the app's one-second minimum padding.

If the separate CTC 110M model and its tokenizer already exist locally, run the acoustic comparison separately:

```sh
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --ctc-model-dir "$HOME/Library/Application Support/FluidAudio/Models/parakeet-ctc-110m-coreml" --repeats 5
```

The worker compares the current dictionary with acoustic boosting alone using the library defaults and a conservative configuration with rescue disabled and minimum similarity `0.85`. It uses the library's size-dependent context-biasing weight and a `0.5` second margin. Both boosting variants reuse identical CTC log probabilities; they do not pay for two independent CTC inferences. Each reported `boostingMS` includes the shared CTC inference plus that variant's rescoring. Variant evaluation order alternates per clip. Loading the CTC models is reported separately. Empty CTC frames, missing token timings, inference errors, or absent comparison outputs fail the run. The worker uses throwing CTC APIs because the convenience session treats inference failure and no correction as the same optional result.

The synthetic corpus uses installed Samantha, Anna, and Lana voices, 175 words per minute, with 18 authored utterances and 36 clips. Every language has names, identifiers, decimals, versions, negations, ambiguous times, quoted words, unrelated controls, and long speech. Noise uses a fixed random seed, white noise at 10 dB global signal-to-noise ratio, and shared gain reduction if the mixture would clip. Voice availability or synthesis failure stops the command. No voice downloads are attempted. System voice versions can change; compare the same generated WAV files using their saved SHA-256 values.

## Save and rescore explicitly

Normal output contains aggregates only. To save raw and corrected text privately, choose a new path outside every Git worktree:

```sh
python3 Benchmarks/benchmark.py run --manifest /private/tmp/voiceapp-corpus/manifest.json --engine parakeet --model-dir "$HOME/Library/Application Support/VoiceApp/models/parakeet/parakeet-tdt-0.6b-v3" --repeats 5 --save-outputs /private/tmp/voiceapp-run/outputs.json > /private/tmp/voiceapp-run-summary.json
python3 Benchmarks/benchmark.py rescore --manifest /private/tmp/voiceapp-corpus/manifest.json --outputs /private/tmp/voiceapp-run/outputs.json
```

Private files use mode `0600`; newly created private directories use `0700`. Existing destinations and destinations inside Git worktrees are rejected. Worker's temporary audio and text files are deleted when it exits. Run `rescore` twice on the same saved output for byte-identical aggregate JSON. Rescoring checks the manifest, audio file hashes, and scoring version. It does not transcribe again. References, clip contents, and saved transcripts are never printed. FluidAudio transcript logging is disabled before inference. Worker console output is discarded. The macOS sandbox denies all network operations in synthesis and worker subprocesses. Provider checks use a separate opt-in test with fixed synthetic sentences.

Keep approved human clips outside Git and supply them explicitly. Do not copy daily dictations, user history, or private recordings into the synthetic corpus.

## Manifest reference

The JSON object has `version: 1`, a `dictionary` array of `{text, aliases}`, and a nonempty `clips` array. Every clip requires these fields:

| Field | Meaning |
| --- | --- |
| `id` | Unique ASCII letters, digits, underscores, or hyphens |
| `audio` | Local WAV path relative to the manifest, or absolute path |
| `reference` | Nonempty expected text |
| `language` | `en`, `de`, or `hr` |
| `condition` | `clean` or `noisy` |
| `targets` | Distinct exact spellings expected in the reference |
| `protected` | Reference phrases or values whose occurrence counts must survive |
| `tags` | Category names; `unchanged` marks a no-edit control |
| `transcript` | Saved raw hypothesis, required only for `--engine replay` |

Replay exercises scoring and the real dictionary matcher. It does not measure recognition latency or audio accuracy. Use `fixtures.py` as the executable manifest example. Its sample text is authored and synthetic.

## Scoring and timings

Word error rate is the total substitution, insertion, and deletion count divided by total reference words, grouped by language, noise condition, and clip length. It is not the average of clip percentages. Word tokens use Unicode NFC and case folding. Decimal/version separators, identifier underscores, and interior apostrophes/hyphens remain significant. Punctuation between words is ignored. Spelled-out numbers are not converted. Exact target hits are case-sensitive whole-word occurrences, capped at their reference count. A `VoiceApp` target cannot be credited by `voiceapp` or `OtherVoiceApp`.

`false_replacements` counts corrected edit events absent from the raw transcript's alignment to the reference. Repeated insertions count independently. These include new wrong words and deletions, not only dictionary terms. Alignment uses minimum edit distance, preferring substitutions on ties, then deletions, then insertions. Ambiguous alignments can affect this diagnostic; inspect an approved subset before changing production matching. `changed_controls`, `protected_failures`, and first/last word errors provide separate checks. Clean controls do not mean a recognizer must produce a perfect transcript; a changed control always records a dictionary edit, even if it fixes an ASR error.

`false_term_insertions` separately counts new excess exact occurrences of dictionary terms beyond both the reference count and the raw transcript count. Recognition errors already in the raw text do not count as new correction errors.

Median uses the middle value or mean of the two middle values. p95 uses nearest rank `ceil(0.95 * n)`. Every distribution reports sample count, minimum, and maximum. Missing files, missing references, duplicate IDs, malformed or failed worker output, worker timeouts, and empty sets exit with status 1 and no valid aggregate. Empty transcriptions are scored as deletions, flagged as incomplete, and exit with status 2. Dictionary timeouts and nonconvergence are counted separately.

`recognitionMS` covers decoder-state construction and completed inference. `dictionaryMS` covers the existing prebuilt matcher under its production CPU/work budget. `pipelineMS` covers recognition through dictionary completion. WAV loading, input padding, matcher construction, and model loading are outside that proxy, with model loading and matcher construction reported separately. An empty matcher is not used as a replacement for the app's real dictionary. Raw and corrected accuracy are scored on the same inference result, so dictionary comparison has identical acoustic inputs.

`first` means the first inference after loading in a fresh process. OS/Core ML caches are not cleared, so this is not hardware-cold startup. Other clips are labeled `warm`. Short clips are below 10 seconds; long clips are 10 seconds or longer. Warm-up cost is separate. Resident memory is measured before loading, after loading/warm-up, and after each clip. It excludes other processes and is not peak memory or energy use.

Warm-up comparisons report paired per-run medians and the spread of baseline medians. A candidate gain below baseline spread is not evidence of improvement. The benchmark leaves the adoption decision inconclusive because actual key release, recorder preparation, cloud correction, paste dispatch, editor arrival, cancellation, idle CPU, and microphone release are unmeasured. They are never represented by invented zero timings. Keep #11 open until those acceptance checks run in a controlled editor.

## Design and scope

The manifest owns the corpus and dictionary. The Swift worker owns inference and measured matching. The Python command owns validation, repetition, saved artifacts, and scoring. This keeps the installed app and its mutable state outside the experiment. A Swift-only implementation would duplicate the corpus/scoring utilities or add them to app code. The small Python command instead uses only the standard library.

The worker calls FluidAudio's local-only loader and the same `CorrectionMatcher` used by VoiceApp. It does not introduce model-manager, recorder, or dictionary behavior changes. Build dependencies stay in `Package.swift`.

## Optional provider check

The offline command never sends a corpus to a provider. To test cloud correction separately, supply a dedicated key through the local environment variable `VOICEAPP_SYNTHETIC_API_KEY`. With that variable set, the following opt-in test sends up to eight hardcoded synthetic sentences to the selected provider. It uses the app's normal request deadline, model default and validator. Provider charges may apply.

```sh
VOICEAPP_SYNTHETIC_PROVIDER=openai swift test --filter DictationCleanupTests.testOptInSyntheticProviderQuality
```

Choose `anthropic` for the other provider. The test checks two intended changes and six controls, including negation, uncertainty and multilingual speech. It prints aggregate counts, median and nearest-rank p95 latency. A fallback or skipped request fails the quality check. An ordinary test run skips this test. Never place a key in a manifest, command argument, report or commit.
