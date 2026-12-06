#!/usr/bin/env python3
"""THROWAWAY probe: run one CLI in a pty, answer nothing but scripted keys, and record every
OSC 7501 / 21337 / title sequence it writes, with times. argv: name, seconds, json-actions, cmd..."""
import json, os, pty, re, select, signal, sys, time
name, secs, actions, argv = sys.argv[1], float(sys.argv[2]), json.loads(sys.argv[3]), sys.argv[4:]
out_dir = os.environ["PROBE_OUT"]; work = os.environ["PROBE_WORK"]
pid, fd = pty.fork()
if pid == 0:
    os.chdir(work); os.execvp(argv[0], argv)
import fcntl, termios, struct
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
t0 = time.time(); raw = bytearray(); events = []; seen = 0; done_actions = set()
OSC = re.compile(rb"\x1b\](7501|21337|0|1|2|9|777|1337);([^\x07\x1b]*)(?:\x07|\x1b\\)")
while time.time() - t0 < secs:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try: chunk = os.read(fd, 65536)
        except OSError: break
        raw.extend(chunk)
        # answer the CLI's terminal queries the way iTerm2 would, minimally
        try:
            if b"\x1b]7501;?" in chunk: os.write(fd, b"\x1b]7501;?\x1b\\")
            if b"\x1b[c" in chunk or b"\x1b[0c" in chunk: os.write(fd, b"\x1b[?62;22c")
        except OSError: pass
        for m in OSC.finditer(bytes(raw), seen):
            seen = m.end()
            events.append({"t": round(time.time() - t0, 1), "osc": m.group(1).decode(), "v": m.group(2).decode("utf-8", "replace")[:200]})
    for i, (at, keys) in enumerate(actions):
        if i not in done_actions and time.time() - t0 >= at:
            done_actions.add(i)
            try: os.write(fd, keys.encode().decode("unicode_escape").encode())
            except OSError: pass
            events.append({"t": round(time.time() - t0, 1), "sent": keys})
screen = re.sub(rb"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\\\)|\x1b[()=>78][0-9A-Za-z]?", b"", bytes(raw)).decode("utf-8","replace")
open(f"{out_dir}/{name}-screen.txt","w").write(screen)
# dedupe consecutive identical events
ded = []
for e in events:
    if not ded or {k: v for k, v in e.items() if k != "t"} != {k: v for k, v in ded[-1].items() if k != "t"}: ded.append(e)
json.dump(ded, open(f"{out_dir}/{name}-osc.json", "w"), indent=0)
open(f"{out_dir}/{name}-raw.bin", "wb").write(raw)
os.kill(pid, signal.SIGTERM); time.sleep(1)
try: os.kill(pid, signal.SIGKILL)
except ProcessLookupError: pass
for e in ded:
    if e.get("osc") in ("7501", "21337") or "sent" in e: print(e)
