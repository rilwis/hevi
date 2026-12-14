// Stream samples to realtime STT at 1x speed; measure accuracy and wait after the last chunk.
// Usage: node bench/realtime.mjs [model ...]   Writes bench/results/rt_<model>.json (score with bench.py --score).
import { readFileSync, writeFileSync, readdirSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";

const root = new URL("..", import.meta.url).pathname;
const env = Object.fromEntries(readFileSync(root + ".env", "utf8").split("\n").filter(l => l.includes("=")).map(l => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1).trim()]));
const ids = readdirSync(root + "samples").filter(f => f.endsWith(".m4a")).map(f => parseInt(f)).sort((a, b) => a - b);
const sleep = ms => new Promise(r => setTimeout(r, ms));

function pcm(id, rate) {  // raw PCM16 mono from the WAV "data" chunk
  const wav = `${root}bench/.wav/${id}-${rate}.wav`;
  if (!existsSync(wav)) execFileSync("afconvert", ["-f", "WAVE", "-d", `LEI16@${rate}`, "-c", "1", `${root}samples/${id}.m4a`, wav]);
  const b = readFileSync(wav);
  for (let i = 12; i < b.length;) {
    const size = b.readUInt32LE(i + 4);
    if (b.toString("ascii", i, i + 4) === "data") return b.subarray(i + 8, i + 8 + size);
    i += 8 + size;
  }
}

const providers = {
  eleven: {
    rate: 16000,
    url: m => `wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=${m}&language_code=vi&audio_format=pcm_16000&commit_strategy=manual`,
    headers: () => ({ "xi-api-key": env.ELEVENLABS_API_KEY }),
    setup: () => [],
    chunk: (b64, last) => [{ message_type: "input_audio_chunk", audio_base_64: b64, commit: last, sample_rate: 16000 }],
    final: m => m.message_type === "committed_transcript" ? m.text : null,
    error: m => /error|exceeded|throttled|invalid/.test(m.message_type ?? "") ? JSON.stringify(m) : null,
  },
  openai: {
    rate: 24000,
    url: () => "wss://api.openai.com/v1/realtime?intent=transcription",
    headers: () => ({ Authorization: `Bearer ${env.OPENAI_API_KEY}` }),
    setup: m => [{ type: "session.update", session: { type: "transcription", audio: { input: {
      format: { type: "audio/pcm", rate: 24000 }, turn_detection: null,
      transcription: m === "gpt-live-transcribe" ? { model: m, languages: ["vi"] } : { model: m, language: "vi" } } } } }],
    chunk: (b64, last) => [{ type: "input_audio_buffer.append", audio: b64 }, ...(last ? [{ type: "input_audio_buffer.commit" }] : [])],
    final: m => m.type === "conversation.item.input_audio_transcription.completed" ? m.transcript : null,
    error: m => m.type === "error" || m.type?.endsWith(".failed") ? JSON.stringify(m.error ?? m) : null,
  },
};

function once(p, model, id) {
  return new Promise(resolve => {
    const audio = pcm(id, p.rate), step = p.rate / 10 * 2;  // 100 ms chunks
    const ws = new WebSocket(p.url(model), { headers: p.headers() });
    let sentLast = 0, done = false;
    const finish = r => { if (!done) { done = true; ws.close(); resolve({ id, ...r }); } };
    setTimeout(() => finish({ err: "timeout" }), audio.length / p.rate / 2 * 1000 + 20000);
    ws.onerror = e => finish({ err: "ws " + (e.message ?? "error") });
    ws.onmessage = e => {
      const m = JSON.parse(e.data), text = p.final(m), err = p.error(m);
      if (err) finish({ err });
      else if (text != null && sentLast) finish({ hyp: text.trim(), sec: +((Date.now() - sentLast) / 1000).toFixed(2) });
    };
    ws.onopen = async () => {
      for (const s of p.setup(model)) ws.send(JSON.stringify(s));
      await sleep(300);
      for (let i = 0; i < audio.length && !done; i += step) {
        const last = i + step >= audio.length;
        for (const msg of p.chunk(audio.subarray(i, i + step).toString("base64"), last)) ws.send(JSON.stringify(msg));
        if (last) sentLast = Date.now(); else await sleep(100);
      }
    };
  });
}

const models = process.argv.slice(2).length ? process.argv.slice(2)
  : ["eleven:scribe_v2_realtime", "eleven:scribe_v3_live", "openai:gpt-live-transcribe", "openai:gpt-4o-transcribe", "openai:gpt-4o-mini-transcribe"];
await Promise.all(models.map(async name => {
  const [prov, model] = name.split(":"), rows = [];
  for (const id of ids) {
    const r = await once(providers[prov], model, id);
    rows.push({ ref: readFileSync(`${root}samples/${id}.txt`, "utf8").trim(), hyp: "", ...r });
    if (r.err) { console.log(name, id, r.err.slice(0, 200)); if (id === ids[0]) break; }
  }
  writeFileSync(`${root}bench/results/rt_${prov}_${model}.json`, JSON.stringify(rows, null, 1));
  console.log("done", name);
}));
