#!/usr/bin/env bash
# fm-codex-hook-inventory.sh - ask the installed Codex whether every enabled
# lifecycle hook it would load for a directory is trusted.
#
# Usage: fm-codex-hook-inventory.sh <dir>
#
# Runs `codex app-server --enable hooks --listen stdio://` as a short-lived
# child and sends only `initialize`, `initialized`, and one read-only
# `hooks/list` request for <dir>; it starts no thread or turn and writes
# nothing, Codex's trust store included. The inventory covers every source
# Codex loads for <dir>: the user's ${CODEX_HOME:-~/.codex}/hooks.json, plugin
# hooks, managed hooks, and the project's .codex/hooks.json (codex-cli 0.178.0
# reads a linked worktree's project hooks from its main checkout, so the main
# checkout answers for every worktree of it). CODEX_HOME is inherited, so the
# caller sets it to the worker's own account root when one is selected.
#
# Exit status and stdout:
#   0  every enabled hook is trusted or managed; prints "trusted <n>", where n
#      counts the enabled hooks (0 when none are installed).
#   1  at least one enabled hook is not trusted; prints one "<key> <status>"
#      line per such hook (status is untrusted, modified, or an unknown value).
#      Codex lists no project hooks for a folder its CODEX_HOME does not trust,
#      so a <dir>/.codex/hooks.json that declares a hook handler but has no
#      project-source hook in the reply prints
#      "<dir>/.codex/hooks.json project-untrusted".
#   2  the inventory could not be read (codex missing, timeout, an error
#      response, a hook load error, or malformed output); prints one reason line.
# A disabled hook never runs and is not counted.
#
# FM_CODEX_HOOK_INVENTORY_TIMEOUT bounds the whole exchange in seconds
# (default 20). Python 3 performs the JSON-RPC exchange.
set -u

if [ "$#" -ne 1 ] || [ "${1:-}" = -h ] || [ "${1:-}" = --help ]; then
  sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'
  [ "$#" -eq 1 ] && exit 0
  exit 2
fi
DIR=$1
if [ ! -d "$DIR" ]; then
  echo "inventory unreadable: $DIR is not a directory"
  exit 2
fi
if ! command -v codex >/dev/null 2>&1; then
  echo "inventory unreadable: codex is not on PATH"
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "inventory unreadable: python3 is not on PATH"
  exit 2
fi
LIMIT=${FM_CODEX_HOOK_INVENTORY_TIMEOUT:-20}
case "$LIMIT" in '' | *[!0-9]* | 0) LIMIT=20 ;; esac

python3 - "$DIR" "$LIMIT" <<'PY'
import json
import os
import selectors
import subprocess
import sys
import time

directory, limit = sys.argv[1], float(sys.argv[2])
deadline = time.monotonic() + limit


def unreadable(reason):
    print("inventory unreadable: " + reason)
    sys.exit(2)


try:
    child = subprocess.Popen(
        ["codex", "app-server", "--enable", "hooks", "--listen", "stdio://"],
        cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, start_new_session=True)
except OSError as exc:
    unreadable("could not start codex app-server: %s" % exc)


def stop():
    try:
        child.stdin.close()
    except OSError:
        pass
    try:
        child.wait(timeout=max(0.5, min(5.0, deadline - time.monotonic())))
    except subprocess.TimeoutExpired:
        # The npm shim runs the native binary as its child; signal the group.
        try:
            os.killpg(child.pid, 9)
        except OSError:
            child.kill()
        child.wait()


def send(message):
    child.stdin.write((json.dumps(message) + "\n").encode())
    child.stdin.flush()


reply = None
try:
    send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
          "params": {"clientInfo": {"name": "fm_hook_inventory", "version": "1"}}})
    send({"jsonrpc": "2.0", "method": "initialized"})
    send({"jsonrpc": "2.0", "id": 2, "method": "hooks/list",
          "params": {"cwds": [directory]}})
    selector = selectors.DefaultSelector()
    selector.register(child.stdout, selectors.EVENT_READ)
    buffered = b""
    while reply is None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            stop()
            unreadable("codex app-server sent no hooks/list reply within %gs" % limit)
        if not selector.select(remaining):
            continue
        chunk = os.read(child.stdout.fileno(), 65536)
        if not chunk:
            stop()
            unreadable("codex app-server exited before its hooks/list reply")
        buffered += chunk
        while b"\n" in buffered and reply is None:
            line, buffered = buffered.split(b"\n", 1)
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if isinstance(message, dict) and message.get("id") == 2:
                reply = message
except (OSError, ValueError) as exc:
    stop()
    unreadable("codex app-server exchange failed: %s" % exc)
stop()

if "error" in reply:
    unreadable("hooks/list returned an error: %s" % json.dumps(reply["error"])[:300])
entries = (reply.get("result") or {}).get("data")
if not isinstance(entries, list) or not entries:
    unreadable("hooks/list returned no inventory for %s" % directory)
enabled = 0
blocking = []
project_listed = False
for entry in entries:
    if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
        unreadable("hooks/list returned a malformed inventory entry")
    if entry.get("errors"):
        unreadable("codex reported hook load errors for %s: %s"
                   % (entry.get("cwd", directory), json.dumps(entry["errors"])[:300]))
    for hook in entry["hooks"]:
        if not isinstance(hook, dict) or not hook.get("key"):
            unreadable("hooks/list returned a hook without a key")
        if hook.get("source") == "project":
            project_listed = True
        if hook.get("enabled") is False:
            continue
        enabled += 1
        status = hook.get("trustStatus")
        if status not in ("trusted", "managed"):
            blocking.append("%s %s" % (hook["key"], status or "unknown"))


def declares_handlers(path):
    try:
        with open(path) as handle:
            events = json.load(handle).get("hooks")
        return any(group.get("hooks") for groups in events.values() for group in groups)
    except (OSError, ValueError, AttributeError, TypeError):
        return True


project_hooks = os.path.join(directory, ".codex", "hooks.json")
if not project_listed and os.path.isfile(project_hooks) and declares_handlers(project_hooks):
    blocking.append("%s project-untrusted" % project_hooks)
if blocking:
    print("\n".join(blocking))
    sys.exit(1)
print("trusted %d" % enabled)
PY
