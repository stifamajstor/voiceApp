#!/usr/bin/env python3
"""Generate synthetic-only speech privately with installed macOS voices, without downloads."""

import argparse
import array
import json
import math
import os
from pathlib import Path
import random
import sys
import wave

from benchmark import BenchmarkError, offline, private_destination


DICTIONARY = [
    {"text": "VoiceApp", "aliases": ["Voice app", "Voice App"]},
    {"text": "ChatGPT", "aliases": ["chat GPT", "Chat GPT"]},
    {"text": "Parakeet", "aliases": ["para keet"]},
    {"text": "Mac", "aliases": ["MEC", "Meg"]},
]

# These authored examples are synthetic fixtures, never collected user dictations.
# Each tuple contains reference, replayed mishearing, exact targets, protected spans, and tags.
EXAMPLES = {
    "en": ("Samantha", [
        ("Open VoiceApp and ChatGPT on the Mac today.", "Open Voice app and chat GPT on the MEC today.",
         ["VoiceApp", "ChatGPT", "Mac"], [], ["names"]),
        ("Keep build_id at 6.1 and version 1.2.3 with 5 percent enabled.", None,
         ["build_id", "6.1", "1.2.3"], ["6.1", "1.2.3", "5"], ["numbers", "identifiers", "unchanged"]),
        ("Do not delete the file and do not send the report.", None, [], ["not"], ["negations", "unchanged"]),
        ('Quote the word "max" and leave ten thirty unchanged.', None, [], ["max", "ten thirty"],
         ["quotes", "ambiguous_time", "unchanged"]),
        ("Please send the report to the team before Friday afternoon.", None, [], [], ["unrelated", "unchanged"]),
        (("Please keep the first word and the last word. " * 5) + "Open VoiceApp and close the window carefully.",
         ("Please keep the first word and the last word. " * 5) + "Open Voice app and close the window carefully.",
         ["VoiceApp"], ["first", "last"], ["long", "names"]),
    ]),
    "de": ("Anna", [
        ("Öffne VoiceApp und ChatGPT auf dem Mac heute.", "Öffne Voice app und chat GPT auf dem MEC heute.",
         ["VoiceApp", "ChatGPT", "Mac"], [], ["names"]),
        ("Lass build_id bei 6.1 und Version 1.2.3 mit 5 Prozent.", None,
         ["build_id", "6.1", "1.2.3"], ["6.1", "1.2.3", "5"], ["numbers", "identifiers", "unchanged"]),
        ("Die Datei nicht löschen und den Bericht nicht senden.", None, [], ["nicht"], ["negations", "unchanged"]),
        ('Zitiere das Wort "max" und lass zehn dreißig unverändert.', None, [], ["max", "zehn dreißig"],
         ["quotes", "ambiguous_time", "unchanged"]),
        ("Bitte sende den Bericht vor Freitag an das Team.", None, [], [], ["unrelated", "unchanged"]),
        (("Bitte behalte das erste Wort und das letzte Wort. " * 5) + "Öffne VoiceApp und schließe das Fenster vorsichtig.",
         ("Bitte behalte das erste Wort und das letzte Wort. " * 5) + "Öffne Voice app und schließe das Fenster vorsichtig.",
         ["VoiceApp"], ["erste", "letzte"], ["long", "names"]),
    ]),
    "hr": ("Lana", [
        ("Otvori VoiceApp i ChatGPT na računalu Mac danas.", "Otvori Voice app i chat GPT na računalu MEC danas.",
         ["VoiceApp", "ChatGPT", "Mac"], [], ["names"]),
        ("Zadrži build_id na 6.1 i verziju 1.2.3 uz 5 posto.", None,
         ["build_id", "6.1", "1.2.3"], ["6.1", "1.2.3", "5"], ["numbers", "identifiers", "unchanged"]),
        ("Nemoj obrisati datoteku i nemoj poslati izvještaj.", None, [], ["Nemoj", "nemoj"], ["negations", "unchanged"]),
        ('Citiraj riječ "max" i ostavi deset trideset nepromijenjeno.', None, [], ["max", "deset trideset"],
         ["quotes", "ambiguous_time", "unchanged"]),
        ("Pošalji izvještaj timu prije petka poslijepodne.", None, [], [], ["unrelated", "unchanged"]),
        (("Sačuvaj prvu riječ i posljednju riječ u ovoj rečenici. " * 5) + "Otvori VoiceApp i pažljivo zatvori prozor.",
         ("Sačuvaj prvu riječ i posljednju riječ u ovoj rečenici. " * 5) + "Otvori Voice app i pažljivo zatvori prozor.",
         ["VoiceApp"], ["prvu", "posljednju"], ["long", "names"]),
    ]),
}


def write_wave(path, samples):
    pcm = array.array("h", samples)
    if sys.byteorder != "little":
        pcm.byteswap()
    with wave.open(str(path), "wb") as out:
        out.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        out.writeframes(pcm.tobytes())
    os.chmod(path, 0o600)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, help="A new private directory outside Git.")
    args = parser.parse_args()
    output = private_destination(args.output)
    output.mkdir(mode=0o700, parents=True)
    clips = []
    for language, (voice, examples) in EXAMPLES.items():
        for index, (reference, transcript, targets, protected, tags) in enumerate(examples):
            base = f"{language}_{index}"
            speech, converted = output / f"{base}.aiff", output / f"{base}.wav"
            offline(["/usr/bin/say", "-v", voice, "-r", "175", "-o", str(speech), reference], timeout=60)
            offline(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                     str(speech), str(converted)], timeout=30)
            with wave.open(str(converted), "rb") as wav:
                pcm = array.array("h", wav.readframes(wav.getnframes()))
                if sys.byteorder != "little":
                    pcm.byteswap()
            speech.unlink()
            # Retain clean endpoints and mix fixed white noise at 10 dB SNR, with no clipping.
            rng = random.Random(f"voiceapp-v1-{base}")
            noise = [rng.gauss(0, 1) for _ in pcm]
            rms = math.sqrt(sum(x * x for x in pcm) / len(pcm))
            noise_rms = math.sqrt(sum(x * x for x in noise) / len(noise))
            mixed = [x + n * rms / (math.sqrt(10) * noise_rms) for x, n in zip(pcm, noise)]
            scale = min(1, 32767 / max(1, max(abs(x) for x in mixed)))
            for condition in ("clean", "noisy"):
                path = output / f"{base}_{condition}.wav"
                samples = pcm if condition == "clean" else [round(x * scale) for x in mixed]
                write_wave(path, samples)
                clips.append({"id": f"{base}_{condition}", "language": language, "condition": condition,
                              "audio": path.name, "reference": reference, "transcript": transcript or reference,
                              "targets": targets, "protected": protected, "tags": tags})
            converted.unlink()
    manifest = {"version": 1, "provenance": "Synthetic macOS say; Samantha/Anna/Lana at 175 wpm; white noise 10 dB SNR; v1",
                "dictionary": DICTIONARY, "clips": clips}
    path = output / "manifest.json"
    path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    os.chmod(path, 0o600)
    print(json.dumps({"status": "created", "synthetic_clips": len(clips)}))


if __name__ == "__main__":
    try:
        main()
    except (BenchmarkError, OSError, ValueError, wave.Error):
        print(json.dumps({"status": "failed", "message": "Synthetic fixture generation failed offline."}), file=sys.stderr)
        sys.exit(1)
