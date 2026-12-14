"""Benchmark Vietnamese STT providers on samples/N.m4a + N.txt. Stdlib only.
Usage: python3 bench/bench.py [model ...]   (keys read from .env, never printed)
"""
import base64, json, os, re, subprocess, sys, time, unicodedata, uuid, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SAMPLES, CACHE, OUT = ROOT / "samples", ROOT / "bench/.wav", ROOT / "bench/results"
ENV = dict(l.split("=", 1) for l in (ROOT / ".env").read_text().split() if "=" in l)

PROMPT = ("Transcribe this Vietnamese speech exactly. The speaker often mixes in English technical terms "
          "and product names (e.g. commit, PR, Meta Box, Slim SEO, Asana, Slack); keep those in English spelling. "
          "Use proper Vietnamese punctuation and capitalization. Drop filler sounds. Output only the transcript.")


def post(url, headers, body, ctype):
    req = urllib.request.Request(url, data=body, headers={**headers, "Content-Type": ctype})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"HTTP {e.code}: {e.read()[:300].decode(errors='replace')}")


def multipart(fields, wav):
    b = uuid.uuid4().hex
    parts = [f'--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode() for k, v in fields.items()]
    parts.append(f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\nContent-Type: audio/wav\r\n\r\n'.encode() + wav + b"\r\n")
    return b"".join(parts) + f"--{b}--\r\n".encode(), f"multipart/form-data; boundary={b}"


def openai(model, wav):
    fields = {"model": model, "language": "vi", "prompt": PROMPT}
    body, ct = multipart(fields, wav)
    return post("https://api.openai.com/v1/audio/transcriptions", {"Authorization": f"Bearer {ENV['OPENAI_API_KEY']}"}, body, ct)["text"]


def gemini(model, wav):
    body = json.dumps({"contents": [{"parts": [{"text": PROMPT}, {"inline_data": {"mime_type": "audio/wav", "data": base64.b64encode(wav).decode()}}]}],
                       "generationConfig": {"temperature": 0}}).encode()
    d = post(f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent", {"x-goog-api-key": ENV["GEMINI_API_KEY"]}, body, "application/json")
    return "".join(p.get("text", "") for p in d["candidates"][0]["content"]["parts"])


def eleven(model, wav):
    body, ct = multipart({"model_id": model, "language_code": "vi", "tag_audio_events": "false"}, wav)
    return post("https://api.elevenlabs.io/v1/speech-to-text", {"xi-api-key": ENV["ELEVENLABS_API_KEY"]}, body, ct)["text"]


MODELS = {
    "openai:gpt-transcribe": openai, "openai:gpt-4o-transcribe": openai, "openai:gpt-4o-mini-transcribe": openai,
    "gemini:gemini-transcribe-1": gemini, "gemini:gemini-3.5-transcribe": gemini,
    "gemini:gemini-3.8-flash": gemini, "gemini:gemini-3.5-flash-lite": gemini,
    "eleven:scribe_v2": eleven, "eleven:scribe_v1": eleven,
}


SAME = {"1": "một", "2": "hai", "3": "ba", "ko": "không", "cám": "cảm"}  # spellings we don't count as errors
JOIN = [("wp slim seo", "wpslimseo"), ("wp slimseo", "wpslimseo"), ("slim seo", "slimseo"), ("meta box", "metabox")]


def words(s):
    s = unicodedata.normalize("NFC", s.lower())
    for a, b in JOIN:
        s = s.replace(a, b)
    return [SAME.get(w, w) for w in re.findall(r"\w+", s)]


def wer(ref, hyp):
    r, h = words(ref), words(hyp)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
    return d[len(h)] / max(len(r), 1)


def wav_of(n):
    CACHE.mkdir(parents=True, exist_ok=True)
    w = CACHE / f"{n}.wav"
    if not w.exists():  # 16 kHz mono PCM, same format the app will record
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(SAMPLES / f"{n}.m4a"), str(w)], check=True)
    return w.read_bytes()


def run(name, ids):
    provider, model = name.split(":")
    rows = []
    for n in ids:
        wav, ref = wav_of(n), (SAMPLES / f"{n}.txt").read_text().strip()
        t = time.time()
        try:
            hyp, err = MODELS[name](model, wav).strip(), None
        except Exception as e:
            hyp, err = "", str(e)
        rows.append({"id": n, "sec": round(time.time() - t, 2), "wer": None if err else round(wer(ref, hyp), 4), "ref": ref, "hyp": hyp, "err": err})
        if err and n == ids[0]:
            break  # model unusable with this key; don't burn 15 calls
    return name, rows


def main():
    assert wer("a b c", "a x c") == 1 / 3 and wer("Xin chào!", "xin chào") == 0
    ids = sorted(int(p.stem) for p in SAMPLES.glob("*.m4a"))
    names = sys.argv[1:] or list(MODELS)
    OUT.mkdir(parents=True, exist_ok=True)
    for n in ids:
        wav_of(n)  # convert before threads start, so they don't race on the same file
    with ThreadPoolExecutor(len(names)) as ex:
        results = dict(ex.map(lambda m: run(m, ids), names))
    print(f"{'model':34} {'ok':>5} {'WER':>7} {'p50 s':>6} {'max s':>6}")
    for name, rows in results.items():
        (OUT / f"{name.replace(':', '_')}.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
        ok = [r for r in rows if r["err"] is None]
        if not ok:
            print(f"{name:34} ERROR {rows[0]['err'][:120]}")
            continue
        # corpus WER: errors weighted by reference length
        tot = sum(len(words(r["ref"])) for r in ok)
        cw = sum(r["wer"] * len(words(r["ref"])) for r in ok) / tot
        secs = sorted(r["sec"] for r in ok)
        print(f"{name:34} {len(ok):>2}/{len(rows):<2} {cw:>7.1%} {secs[len(secs) // 2]:>6.2f} {secs[-1]:>6.2f}")


if __name__ == "__main__":
    main()
