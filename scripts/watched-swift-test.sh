#!/usr/bin/env bash
# Runs `swift test` and does not let it hang without a word. What the workflow's test step
# runs (.github/workflows/macos.yml); it works on a developer Mac the same way.
#
#   scripts/watched-swift-test.sh [arguments of swift test]
#
# `swift test` writes through a pipe in blocks of some kilobytes, so the log of a run that
# hangs ends long before the test that hangs: here it writes to a terminal of its own, line
# by line, and every line is passed on at once and kept in a file.
#
# When nothing was written for SWIFT_TEST_QUIET_SECONDS (default 600), or the whole run takes
# longer than SWIFT_TEST_TOTAL_SECONDS (default 2400), the run is ended and fails with
# status 124, after saying what it was doing:
#   - the tests that started and have no result
#   - the stacks of every thread of the test process (`sample`), which is where a test that
#     waits for ever shows what it waits for
#
# SWIFT_TEST_LOG: the file the output is kept in (default: swift-test.log in $RUNNER_TEMP or
# $TMPDIR).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
TEMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
LOG="${SWIFT_TEST_LOG:-${TEMP%/}/swift-test.log}"
: > "$LOG"

exec /usr/bin/python3 -I - "$LOG" "${SWIFT_TEST_QUIET_SECONDS:-600}" "${SWIFT_TEST_TOTAL_SECONDS:-2400}" "$@" <<'PY'
import os, pty, re, select, signal, subprocess, sys, time

log_path, quiet_limit, total_limit, arguments = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), sys.argv[4:]
out = sys.stdout.buffer

def say(text):
    out.write(text.encode("utf-8", "replace")); out.flush()

# A terminal of its own for swift test: it writes line by line then. Wide, so that no line is folded.
master, slave = pty.openpty()
try:
    import fcntl, struct, termios
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 250, 0, 0))
except Exception:
    pass
# (TERM=dumb: the build's progress as lines of its own, not one line drawn over and over.)
child = subprocess.Popen(["swift", "test"] + arguments, stdin=subprocess.DEVNULL, stdout=slave, stderr=slave, start_new_session=True,
                         env=dict(os.environ, TERM="dumb"))
os.close(slave)

log = open(log_path, "ab")
began = last = time.time()
why = None
while True:
    ready, _, _ = select.select([master], [], [], 5)
    now = time.time()
    if ready:
        try:
            data = os.read(master, 65536)
        except OSError:
            data = b""
        if not data:
            break
        data = data.replace(b"\r\n", b"\n")
        out.write(data); out.flush()
        log.write(data); log.flush()
        last = now
    elif child.poll() is not None:
        break
    if now - last > quiet_limit:
        why = "nothing was written for %d seconds" % quiet_limit
        break
    if now - began > total_limit:
        why = "the tests took longer than %d seconds" % total_limit
        break
log.close()

if why is None:
    sys.exit(child.wait())

say("\n::error::swift test was ended: %s. What it was doing follows.\n" % why)

# The tests that started and have no result.
text = re.sub(r"\x1b\[[0-9;]*m", "", open(log_path, errors="replace").read())
started = re.findall(r"^◇ Test (\S+?\(.*?\)) started\.", text, re.M)
ended = set(re.findall(r"^[✔✘━] Test (\S+?\(.*?\)) (?:with \d+ test cases? )?(?:passed|failed) after", text, re.M))
ended |= set(re.findall(r"^[➜✔✘] Test (\S+?\(.*?\)) skipped", text, re.M))
# (Of the test process that was running: what came before its "Test run started" has ended.)
tail = text[text.rfind("Test run started"):] if "Test run started" in text else text
open_ = [t for t in started if t not in ended and (t + " started.") in tail]
say("\n%d tests started and have no result:\n" % len(open_))
for name in open_:
    say("  " + name + "\n")
summary = os.environ.get("GITHUB_STEP_SUMMARY")
if summary:
    with open(summary, "a", encoding="utf-8") as f:
        f.write("### swift test was ended: %s\n\nTests that started and have no result:\n\n" % why)
        for name in open_:
            f.write("- `%s`\n" % name)
        f.write("\nThe stacks of the test process are in the log of the step.\n")

# The processes of the run: swift test, its builds, and the test process itself.
def descendants(root):
    try:
        table = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,command="], capture_output=True, text=True, timeout=30).stdout
    except Exception:
        return []
    rows = []
    for line in table.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2]))
    found, wave = [], {root}
    while wave:
        nxt = set()
        for pid, parent, command in rows:
            if parent in wave:
                found.append((pid, command)); nxt.add(pid)
        wave = nxt
    return found

family = descendants(child.pid)
say("\nThe processes of the run:\n")
for pid, command in family:
    say("  %d %s\n" % (pid, command[:200]))
for pid, command in family:
    if "swiftpm-testing-helper" not in command and ".xctest" not in command:
        continue
    say("\n::group::Stacks of the test process %d\n" % pid)
    for tool in (["/usr/bin/sample"], ["/usr/bin/sudo", "-n", "/usr/bin/sample"]):
        try:
            result = subprocess.run(tool + [str(pid), "3", "-mayDie"], capture_output=True, text=True, timeout=120)
        except Exception as exc:
            say("sample did not run: %s\n" % exc); continue
        if result.returncode == 0 and "Call graph:" in result.stdout:
            # The call graph, without the list of loaded libraries behind it.
            say(result.stdout.split("Binary Images:")[0])
            break
        say("sample said: %s\n" % (result.stderr.strip() or result.stdout.strip())[:400])
    say("::endgroup::\n")

# Ended: the run and everything it started, and nothing else.
for sig in (signal.SIGTERM, signal.SIGKILL):
    try:
        os.killpg(child.pid, sig)
    except OSError:
        pass
    for pid, _ in family:
        try:
            os.kill(pid, sig)
        except OSError:
            pass
    time.sleep(2)
sys.exit(124)
PY
