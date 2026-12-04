#!/usr/bin/env python3
"""Drive choose_desktop() through a real pty and print what it selected.

Used by tests/test-phase19.sh. Kept in a file of its own so the shell test does
not have to embed Python whose string escaping has to survive two languages --
that is exactly what broke twice while this was being written.

Reads from the environment: ANSWER (what to type), NODE (0/1, a render node
exists), ROOT, MANIFEST, DESK_LIB. Prints the selected desktop name, or nothing
when the menu refused.
"""
import os
import pty
import select
import sys

root = os.environ["ROOT"]
manifest = os.environ["MANIFEST"]
desklib = os.environ["DESK_LIB"]
node = os.environ.get("NODE", "0")
answer = os.environ.get("ANSWER", "")

inner = os.path.join(root, "tests", ".ask-desktop-%d.sh" % os.getpid())
with open(inner, "w") as f:
    f.write("cd '%s' || exit 1\n" % root)
    f.write(". '%s'\n" % manifest)
    f.write(". '%s'\n" % desklib)
    f.write("d=$(choose_desktop %s) || exit 1\n" % node)
    # A single printf with no backslash in its format: %% would be a shell
    # printf directive, so the markers are plain text and the name is %s.
    f.write("printf '__D__%s' \"$d\"\n")
    f.write("printf '__EOL__'\n")

pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", inner])

os.write(fd, (answer + "\n").encode())

# Read until the child closes the pty, but never wait for it forever.
#
# Two ways this hung on CI while passing here: select() could return "ready"
# with EOF pending (read then raises OSError, handled), or the child could sit
# blocked on something other than its stdin -- in which case select() simply
# times out every iteration, the loop exits, and then waitpid(pid, 0) blocks for
# as long as the child lives. The waitpid is the dangerous one: bounded budget,
# then SIGKILL, then a non-blocking reap.
import signal
import time

out = b""
deadline = time.time() + 20
while time.time() < deadline:
    try:
        ready, _, _ = select.select([fd], [], [], 1)
        if not ready:
            continue
        chunk = os.read(fd, 4096)
        if not chunk:
            break
        out += chunk
    except OSError:
        break

waited = 0.0
while waited < 5:
    done, _ = os.waitpid(pid, os.WNOHANG)
    if done:
        break
    time.sleep(0.1)
    waited += 0.1
else:
    # Still alive: it is not going to finish. Kill it rather than block.
    try:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
    except OSError:
        pass
try:
    os.close(fd)
except OSError:
    pass
try:
    os.unlink(inner)
except OSError:
    pass

text = out.decode("utf-8", "replace").replace("\r", "")
head = text.find("__D__")
if head != -1:
    tail = text.find("__EOL__", head)
    if tail != -1:
        name = text[head + len("__D__"):tail].strip()
        if name:
            sys.stdout.write(name + "\n")
