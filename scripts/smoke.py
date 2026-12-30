"""Offline application smoke test. All CLIs are stand-ins in a private temporary directory."""
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
import signal
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import threading
import time
import wave

binary = Path(sys.argv[1] if len(sys.argv) > 1 else "dist/vox").resolve(strict=True)
with tempfile.TemporaryDirectory(dir="/private/tmp") as folder:
    root = Path(folder)
    env = dict(os.environ, PATH=folder + ":/usr/bin:/bin", VOX_CONFIG_DIR=folder,
               VOX_DATA_DIR=folder, VOX_RUNTIME_DIR=folder)
    for name in ("OPENAI_API_KEY", "GEMINI_API_KEY", "VOX_SNAPSHOTS"):
        env.pop(name, None)

    def cli(*args):
        p = subprocess.run([binary, *args, "--json"], env=env, capture_output=True,
                           text=True, timeout=12)
        if p.returncode:
            raise RuntimeError((p.stdout, p.stderr))
        return json.loads(p.stdout)

    def fixture(name, code):
        script = root / name
        script.write_text("#!" + sys.executable + "\n" + code)
        script.chmod(0o700)

    clip = root / "example.wav"
    with wave.open(str(clip), "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        w.writeframes(b"".join(struct.pack("<h", int(math.sin(i * 0.1) * 6000)) for i in range(16000)))
    fixture("agy", """
import os, json, sys, pathlib
assert "--dangerously-skip-permissions" not in sys.argv
assert "--print" not in sys.argv and "--input-format" in sys.argv
assert not any("private-sample" in arg or "Superwhisper" in arg for arg in sys.argv)
fallback = "reject-warmup" in sys.argv
print('{"event":"init"}', flush=True)
for turn, line in enumerate(sys.stdin):
    msg = json.loads(line)["message"]["content"]
    if fallback:
        if "Reply READY" in msg:
            print('{"event":"result","result":{"status":"ERROR"}}', flush=True)
            break
        assert turn == 0 and "private-sample" in msg and "Superwhisper" in msg
        print('{"event":"result","result":{"status":"SUCCESS","response":"private retry"}}', flush=True)
        continue
    if "queued-fixture" in sys.argv and turn:
        import time
        token = next(value for value in ("clip-a", "clip-b", "clip-c") if value in msg)
        reply = json.dumps({"event":"result","result":{"status":"SUCCESS","response":token}})
        print(reply[:10], end="", flush=True)
        time.sleep(0.04)
        print(reply[10:], flush=True)
        continue
    if "read_file" in msg:
        path = pathlib.Path(msg.split("recording: ")[1].splitlines()[0])
        assert path.is_file() and path.parent == pathlib.Path.cwd()
    print(json.dumps({"event":"result","result":{"status":"SUCCESS","response":"turn %s" % turn,
        "usage":{"input_tokens":11,"output_tokens":5}}}),flush=True)
""")
    fixture("codex", """
import sys, pathlib
assert sys.argv[1] == "exec" and "read-only" in sys.argv
assert "Hej super whisper" in sys.stdin.read()
pathlib.Path(sys.argv[sys.argv.index("-o")+1]).write_text("Formatted super whisper")
print('{"usage":{"input_tokens":5,"output_tokens":8}}')
""")
    fixture("superwhisper", """
import pathlib, sys
assert sys.argv[1] == "transcribe" and pathlib.Path(sys.argv[2]).exists()
print('{"text":"Hej super whisper"}')
""")
    # Exercise real URLSession redirects and response limits with a local-only dummy credential.
    class Provider(BaseHTTPRequestHandler):
        calls = []

        def log_message(self, *args):
            pass

        def do_POST(self):
            assert self.path == "/valid/audio/transcriptions"
            assert self.headers["Authorization"] == "Bearer fixture-token"
            self.rfile.read(int(self.headers["Content-Length"]))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"text":"Hej super whisper","usage":{"seconds":20.5}}')

        def do_GET(self):
            self.calls.append(self.path)
            if self.path == "/redirect/models":
                self.send_response(307)
                self.send_header("Location", "/unexpected")
                self.end_headers()
                return
            if self.path == "/large/models":
                self.send_response(200)
                self.send_header("Content-Length", str(10 * 1024 * 1024 + 1))
                self.end_headers()
                try:
                    for _ in range(160):
                        self.wfile.write(b"x" * 65536)
                    self.wfile.write(b"x")
                except (BrokenPipeError, ConnectionResetError):
                    pass  # The client can cancel as soon as it sees Content-Length.
                return
            if self.path == "/valid/models":
                assert self.headers["Authorization"] == "Bearer fixture-token"
                self.send_response(200)
                self.end_headers()
                for part in [b'{"data":[', b'{"id":"whisper-1"}', b']}']:
                    self.wfile.write(part)
                    self.wfile.flush()
                return
            self.send_error(404)

    with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        server_thread = threading.Thread(target=server.serve_forever, daemon=True)
        server_thread.start()
        try:
            for path, error in [("redirect", "HTTP 307"), ("large", "too large"), ("valid", None)]:
                endpoint = f"http://127.0.0.1:{server.server_port}/{path}/audio/transcriptions"
                cli("set", "openai-url", endpoint)
                proc = subprocess.run([binary, "probe", "openai", "--json"], capture_output=True,
                                      text=True, timeout=12, env=dict(env, OPENAI_API_KEY="fixture-token"))
                result = json.loads(proc.stdout)
                if error:
                    assert proc.returncode and error in result["error"], (path, result)
                    assert "fixture-token" not in proc.stdout + proc.stderr
                else:
                    assert proc.returncode == 0 and result["candidates"] == ["whisper-1"], result
            assert Provider.calls == ["/redirect/models", "/large/models", "/valid/models"]
            # The provider can return a duration for an import Core Audio cannot decode.
            imported = root / "example.webm"
            imported.write_bytes(b"fixture recognized only by the loopback provider")
            isolated = root / "import"
            isolated.mkdir(mode=0o700)
            local = dict(env, VOX_DATA_DIR=str(isolated), VOX_CONFIG_DIR=str(isolated),
                         VOX_RUNTIME_DIR=str(isolated), OPENAI_API_KEY="fixture-token")
            def run_import(*args):
                return json.loads(subprocess.check_output([binary, *args, "--json"], env=local, timeout=12))
            run_import("set", "openai-url", f"http://127.0.0.1:{server.server_port}/valid/audio/transcriptions")
            run_import("set", "stt", "openai")
            item = run_import("transcribe", imported, "--backend", "codex", "--no-paste")
            assert item["durationMs"] == 20500
            assert [u["activeSeconds"] for u in item["usages"]] == [20.5, 20.5]
            assert run_import("usage")["audioSeconds"] == 20.5
        finally:
            server.shutdown()
            server_thread.join()
    print("PASS: loopback catalog, redirects refused, response size cap, credentials kept private")

    for setting in ("toggle-hotkey", "open-hotkey", "ptt-key"):
        cli("set",setting,"none")
    assert len(cli("modes")) == 7
    assert not cli("status")["guiRunning"]
    app = subprocess.Popen([binary,"--background"],env=env)
    try:
        for i in range(60):
            if cli("status")["guiRunning"]:
                break
            time.sleep(0.1)
        assert cli("status")["pid"] == app.pid
        subprocess.run([binary, "--background"], env=env, check=True, timeout=8)
        assert cli("status")["pid"] == app.pid
        assert cli("cancel")["ok"]
        cli("set","stt","superwhisper")
        cli("set","post","codex")
        item = cli("transcribe",clip,"--no-paste")
        assert item["rawText"] == "Hej super whisper"
        assert item["finalText"] == "Formatted Superwhisper"
        assert cli("usage")["totalTokens"] == 13
        assert cli("history","--limit","1")[0]["id"] == item["id"]
        cli("set","post","none")
        cli("set","stt","agy")
        assert cli("worker")["ok"]
        assert cli("status")["warmWorkerRunning"]
        for n in range(9):
            item = cli("transcribe",clip) if n == 0 else cli("process","test","--backend","agy")
            assert item["finalText"] == "turn %s" % (1+n%8), item
        cli("set","agy-model","other")
        assert cli("process","test","--backend","agy")["finalText"] == "turn 1"
        assert cli("usage")["totalTokens"] == 173
        # A filtered or malformed reset must never clear lifetime counters.
        ledger = root / "ledger.json"
        saved = ledger.read_bytes()
        for args in (["--period", "today"], ["--period", "7d"], ["--period", "30d"],
                     ["--period", "bogus"], ["--period", "today", "--period", "all"], ["today"]):
            result = subprocess.run([binary, "usage", "--reset", *args, "--json"], env=env,
                                    capture_output=True, text=True, timeout=12)
            assert result.returncode and not json.loads(result.stdout)["ok"], args
            assert ledger.read_bytes() == saved, args
        assert cli("usage","--reset")["ok"] and cli("usage")["models"] == []
        assert cli("status")["historyCount"] == 11
        cli("set", "agy-model", "queued-fixture")
        clips = ["clip-a", "clip-b", "clip-c"]
        with ThreadPoolExecutor(max_workers=3) as pool:
            replies = list(pool.map(lambda clip: cli("process", clip, "--backend", "agy"), clips))
        assert [reply["finalText"] for reply in replies] == clips
        print("PASS: concurrent worker requests receive their own fragmented replies")
        cli("set", "agy-model", "reject-warmup")
        cold = subprocess.run([binary, "process", "-", "--backend", "agy", "--json"],
                              input="private-sample", text=True, env=env, capture_output=True,
                              check=True, timeout=12)
        assert json.loads(cold.stdout)["finalText"] == "private retry"
        print("PASS: failed worker warmup retries via stdin without exposing the prompt in argv")
        if "--glow" in sys.argv:
            for phase in ["listening","transcribing","done","hide"]:
                assert cli("glow","--phase",phase)["ok"]
        print("PASS: app IPC, configuration, two-stage CLI, worker reuse, recycling, model switch, history and usage")
    finally:
        if app.poll() is None:
            app.terminate()
            app.wait(timeout=10)

    # Cold-start the menu bar through the CLI. This test profile has its own
    # private socket and all global shortcuts are disabled.
    assert not cli("status")["guiRunning"]
    assert cli("glow", "--phase", "hide")["ok"]
    state = cli("status")
    assert state["guiRunning"] and state["phase"] == "Idle"
    pid = state["pid"]
    cmd = subprocess.check_output(["ps", "-p", str(pid), "-o", "command="], text=True).strip()
    # macOS can report /tmp for an executable resolved through /private/tmp.
    path, _, flag = cmd.rpartition(" ")
    assert flag == "--background" and Path(path).samefile(binary), cmd
    os.kill(pid, signal.SIGTERM)
    for i in range(30):
        if not cli("status")["guiRunning"]:
            break
        time.sleep(0.1)
    assert not cli("status")["guiRunning"]
    print("PASS: cold CLI starts the background app")
