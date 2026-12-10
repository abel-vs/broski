// Probes the GPT Live protocol from the terminal: bun scripts/gpt-live-probe.ts ["text to say"]
// Reads OPENAI_API_KEY from .env (Bun loads it). Prints event types and counts, never the key or audio.
const key = process.env.OPENAI_API_KEY;
if (!key) throw new Error("OPENAI_API_KEY missing (put it in .env)");
const text = process.argv[2] ?? "Say hello to me in one short, cheerful sentence.";
// Optional: a raw 24 kHz mono PCM16 file streamed as the user's voice, 4 s after the start.
const speech = process.argv[3] ? new Uint8Array(await Bun.file(process.argv[3]).arrayBuffer()) : null;
let speechAt = -1;
let inputTranscript = "";

const ws = new WebSocket("wss://api.openai.com/v1/live/sessions", {
  headers: { Authorization: `Bearer ${key}` },
} as unknown as string[]);
const counts = new Map<string, number>();
let audioBytes = 0;
let transcript = "";
const started = Date.now();

ws.onopen = () => {
  console.log("open");
  ws.send(JSON.stringify({
    type: "session.start",
    session: {
      model: "gpt-live-1",
      instructions: "You are Broski, a playful chess pawn. Keep replies short.",
      audio: { format: { type: "audio/pcm", rate: 24000 }, output: { voice: "vesper" } },
    },
  }));
};
ws.onmessage = (event) => {
  const raw = JSON.parse(String(event.data));
  counts.set(raw.type, (counts.get(raw.type) ?? 0) + 1);
  if (raw.type === "session.output_audio.delta") audioBytes += (raw.delta.length * 3) / 4;
  else if (raw.type === "session.output_transcript.delta") transcript += raw.delta;
  else if (raw.type === "session.input_transcript.delta") inputTranscript += raw.delta;
  else console.log(`${Date.now() - started}ms`, raw.type, raw.type === "error" ? JSON.stringify(raw.error) : "");
  if (raw.type === "session.started") {
    // Live is full duplex and paced by the input stream: feed 40 ms of silence at a time, as a
    // muted microphone would.
    const silence = Buffer.alloc(1920);
    const begin = Date.now();
    setInterval(() => {
      let frame = silence;
      if (speech && Date.now() - begin > 4000) {
        if (speechAt < 0) speechAt = 0;
        if (speechAt < speech.length) {
          frame = Buffer.from(speech.subarray(speechAt, speechAt + 1920));
          if (frame.length < 1920) frame = Buffer.concat([frame, Buffer.alloc(1920 - frame.length)]);
          speechAt += 1920;
        }
      }
      ws.send(JSON.stringify({ type: "session.input_audio.append", audio: frame.toString("base64") }));
    }, 40);
    // Without a delegation backend, text reaches the model as a thinking cue (as the chess
    // app's connection greeting does); the student's voice arrives via session.input_audio.append.
    ws.send(JSON.stringify({ type: "session.thinking.append", content: `Speak now, one time: ${text}`, delegation_id: null }));
  }
};
ws.onerror = (e) => console.log("error", (e as ErrorEvent).message ?? e);
ws.onclose = (e) => {
  console.log("closed", e.code, e.reason);
  report();
  process.exit(0);
};

function report() {
  console.log("events:", Object.fromEntries(counts));
  console.log(`audio: ${(audioBytes / 48000).toFixed(2)}s of 24 kHz PCM16`);
  console.log("heard:", inputTranscript);
  console.log("transcript:", transcript);
}

setTimeout(() => {
  ws.send(JSON.stringify({ type: "session.close" }));
  setTimeout(() => { report(); process.exit(0); }, 1500);
}, 16000);
