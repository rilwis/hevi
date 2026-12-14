"""Simulate approach C: cut audio at pauses while speaking, transcribe each chunk with scribe_v1 as soon as it is cut.
Reports accuracy of the joined text and the wait after the user stops speaking.
Usage: python3 bench/chunked.py   (writes bench/results/chunked_scribe_v1.json)
"""
import array, json, time, wave
from bench import ROOT, SAMPLES, OUT, eleven, wav_of

FRAME = 1600            # 100 ms at 16 kHz
SILENCE_RMS = 500       # below this a frame counts as silence
MIN_PAUSE, MIN_CHUNK = 6, 100  # cut after >= 600 ms of silence, only once the chunk is >= 10 s


def cuts(pcm):
    """Frame indexes where a chunk ends (middle of a pause). Same rule the app uses."""
    out, start, quiet = [], 0, 0
    for f in range(len(pcm) // FRAME):
        x = pcm[f * FRAME:(f + 1) * FRAME]
        rms = (sum(v * v for v in x) / FRAME) ** 0.5
        quiet = quiet + 1 if rms < SILENCE_RMS else 0
        if quiet >= MIN_PAUSE and f - start >= MIN_CHUNK:
            cut = f - quiet // 2
            out.append(cut); start = cut; quiet = 0
    return out


def wav_bytes(pcm):
    import io
    b = io.BytesIO()
    with wave.open(b, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(pcm.tobytes())
    return b.getvalue()


rows = []
for n in sorted(int(p.stem) for p in SAMPLES.glob("*.m4a")):
    wav_of(n)
    with wave.open(str(ROOT / f"bench/.wav/{n}.wav")) as w:
        pcm = array.array("h", w.readframes(w.getnframes()))
    bounds = [0] + [c * FRAME for c in cuts(pcm)] + [len(pcm)]
    texts, ready = [], 0.0
    for a, b in zip(bounds, bounds[1:]):
        t = time.time()
        texts.append(eleven("scribe_v1", wav_bytes(pcm[a:b])).strip())
        # chunk is sent when its audio ends; final text is ready when the slowest-finishing chunk returns
        ready = max(ready, b / 16000 + time.time() - t)
    sec = round(ready - len(pcm) / 16000, 2)
    rows.append({"id": n, "sec": sec, "chunks": len(texts), "ref": (SAMPLES / f"{n}.txt").read_text().strip(), "hyp": " ".join(texts), "err": None})
    print(n, len(texts), "chunks, wait", sec)
(OUT / "chunked_scribe_v1.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
