"""Offline release benchmarks with a full synthetic ledger and a loopback catalog."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import wave

binaries = [Path(p).resolve(strict=True) for p in (sys.argv[1:] or ["dist/vox"])]
stamp = "2026-01-01T10:00:00Z"
usage = dict(backend="openai", model="gpt-4o-mini-transcribe", requests=1, inputTokens=300,
             audioInputTokens=300, textInputTokens=0, outputTokens=10, totalTokens=310,
             audioSeconds=8, lastUsed=stamp)
event = dict(usage, activeSeconds=8, stage="transcription", latencyMs=744, timestampUtcMs=1767261600000,
             billing={"path": "metered_api", "provider": "openai"})
row = dict(timestamp=stamp, modeId="clean", modeName="Clean", language="en",
           transcriptionBackend="openai", postProcessBackend="none", durationMs=8000,
           rawText="test " * 120, finalText="Test. " * 120, error="", usages=[event])
ledger = json.dumps(dict(history=[dict(row, id=str(n)) for n in range(500)],
                         usage=[{k: v * 5000 if isinstance(v, int) else v for k, v in usage.items()}],
                         usageEvents=[event] * 5000), separators=(",", ":")).encode()


class Catalog(BaseHTTPRequestHandler):
    payload = json.dumps({"data": [{"id": "whisper-1"}], "padding": "X" * 1048576}).encode()

    def log_message(self, *args):
        pass

    def do_GET(self):
        assert self.path == "/v1/models"
        self.send_response(200)
        self.send_header("Content-Length", str(len(self.payload)))
        self.end_headers()
        self.wfile.write(self.payload)


with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Catalog) as server:
    env = dict(os.environ, VOX_CONFIG_DIR=tmp, VOX_DATA_DIR=tmp, VOX_RUNTIME_DIR=tmp,
               OPENAI_API_KEY="fixture", GEMINI_API_KEY="fixture")
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def invoke(binary, *args):
        raw = subprocess.check_output([binary, *args, "--json"], env=env, timeout=15)
        return json.loads(raw)

    endpoint = f"http://127.0.0.1:{server.server_port}/v1/audio/transcriptions"
    invoke(binaries[0], "set", "openai-url", endpoint)
    invoke(binaries[0], "set", "stt", "custom")
    invoke(binaries[0], "set", "custom", "test -s {audio} && printf synthetic")
    config = json.loads((Path(tmp) / "config.json").read_text())
    if config["openaiBaseUrl"] != endpoint or config["transcriptionBackend"] != "custom":
        raise RuntimeError("Offline fixture was not configured")
    sample = Path(tmp) / "sample.wav"
    with wave.open(str(sample), "wb") as audio:
        audio.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        audio.writeframes(b"\x00\x10\x00\xf0" * 8000)
    path = Path(tmp) / "ledger.json"
    cases = [
        (["status"], lambda s: s["historyCount"] == 500 and not s["guiRunning"]),
        (["history", "--limit", "1"], lambda h: len(h) == 1 and h[0]["id"] == "0"),
        (["usage"], lambda u: u["totalRequests"] == 5000 and u["totalTokens"] == 1550000),
        (["process", "synthetic", "--backend", "none"], lambda e: e["finalText"] == "synthetic"),
        (["transcribe", sample, "--backend", "none"], lambda e: e["finalText"] == "synthetic" and e["durationMs"] == 1000),
        (["probe", "openai"], lambda c: c["candidates"] == ["whisper-1"]),
    ]
    print(f"Median of 9 runs after warmup, ms. Ledger {len(ledger):,} bytes. Columns in argument order.")
    for args, validate in cases:
        timings = [[] for _ in binaries]
        for run in range(10):
            # Alternate execution order to avoid favoring a warm filesystem cache.
            order = range(len(binaries))
            for i in (reversed(order) if run % 2 else order):
                binary = binaries[i]
                path.write_bytes(ledger)
                start = time.perf_counter()
                result = invoke(binary, *args)
                elapsed = (time.perf_counter() - start) * 1000
                assert validate(result), args
                if run:
                    timings[i].append(elapsed)
        print(f"{args[0]:10}", *(f"{statistics.median(times):8.1f}" for times in timings), flush=True)
    server.shutdown()
