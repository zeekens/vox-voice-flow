"""Offline application smoke test. All CLIs are stand-ins in a private temporary directory."""
import json
import math
import os
import signal
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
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
        assert cli("usage","--reset")["ok"] and cli("usage")["models"] == []
        assert cli("status")["historyCount"] == 11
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
