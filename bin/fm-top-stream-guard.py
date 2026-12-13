#!/usr/bin/env python3
"""Top-stream start guard: refuse non-top work while a startable top-stream row waits.

Usage: fm-top-stream-guard.py check <task-id> <root-config-dir> [--drain-class <class>] [--override <reason>]
FM_HOME selects the home that is spawning.

bin/fm-spawn.sh runs it for a fresh ship spawn. It reads the same top_stream object that bin/fm-fleet-alarm.py reads
from <root-config-dir>/fleet-alarm.json (name, home, id_prefixes, band_pattern) and matches rows with the alarm's own
matcher, so the stream is defined once. The rows are this home's `stream` rows from
`bin/fm-fleet-snapshot.sh --secondmate-home-summary`.

Exit 0: launch. This covers no top_stream config, a home that is not the stream's owning home (read from the
.fm-secondmate-home marker), a task that belongs to the stream, a declared exempt PR-drain class (EXEMPT_CLASSES:
security, cve, the landing classes, lee-explicit and production-outage; sdlc-fix, brittle-test and gate-speed are
not exempt), no startable stream row (queued, no hold, no unresolved blocker, no hold-until after today), and an
override. A config or summary that cannot be read prints one `warning:` line and launches, as the branch cap does.
Exit 3: refused. The message names the waiting rows and the override flag.
--override <reason> launches anyway and prints the override log line on stdout:
<UTC time><TAB><task><TAB><reason><TAB><waiting top rows, comma separated>. The guard writes no file; bin/fm-spawn.sh
appends that line to data/top-stream-overrides.log only once the launch has succeeded, so a deferred or failed spawn
logs nothing. An empty reason is not an override.
"""
import importlib.util
import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

BIN = Path(__file__).resolve().parent
HOME = Path(os.environ.get('FM_HOME', BIN.parent)).resolve()
REFUSED = 3
SUMMARY_TIMEOUT = 60
EXEMPT_CLASSES = ('security', 'cve', 'restack', 'red-gate-fix', 'returned-pr-fix', 'review', 'lee-explicit',
                  'production-outage')


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, BIN / filename)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def warn(text):
    print(f'warning: top-stream start guard: {text}; launching anyway', file=sys.stderr)


def own_home_id():
    marker = HOME / '.fm-secondmate-home'
    try:
        return marker.read_text().splitlines()[0].strip() if marker.is_file() and not marker.is_symlink() else None
    except (OSError, IndexError):
        return None


def main(argv):
    if len(argv) < 4 or argv[1] != 'check':
        print(__doc__, file=sys.stderr)
        return 2
    task, config_dir = argv[2], Path(argv[3])
    drain_class = override = ''
    rest = argv[4:]
    while rest:
        if rest[0] in ('--drain-class', '--override') and len(rest) >= 2:
            if rest[0] == '--drain-class':
                drain_class = rest[1]
            else:
                override = rest[1].strip()
            rest = rest[2:]
        else:
            print(__doc__, file=sys.stderr)
            return 2
    alarm = load('fm_fleet_alarm_for_guard', 'fm-fleet-alarm.py')
    path = config_dir / 'fleet-alarm.json'
    if not path.is_file():
        return 0
    try:
        supplied = json.loads(path.read_text())
        top = alarm.top_stream_config(supplied.get('top_stream') if isinstance(supplied, dict) else None)
    except (OSError, ValueError) as error:
        warn(f'{path} is unreadable ({error})')
        return 0
    if top is None or own_home_id() != top['home']:
        return 0
    if drain_class in EXEMPT_CLASSES:
        return 0
    try:
        done = subprocess.run([str(BIN / 'fm-fleet-snapshot.sh'), '--secondmate-home-summary'], capture_output=True,
                              text=True, timeout=SUMMARY_TIMEOUT, env={**os.environ, 'FM_HOME': str(HOME)})
        if done.returncode != 0:
            raise ValueError(f'the home summary failed ({done.stderr.strip()[:200]})')
        rows = alarm.top_stream_rows(json.loads(done.stdout))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        warn(f'the stream rows cannot be read ({error})')
        return 0

    def in_stream(row):
        return (row['id'].startswith(top['id_prefixes'])
                or (top['band'] is not None and top['band'].search(row.get('band') or '') is not None))
    own = next((row for row in rows if row['id'] == task), None)
    if (own and in_stream(own)) or task.startswith(top['id_prefixes']):
        return 0
    waiting = sorted(row['id'] for row in rows if in_stream(row) and row['startable'])
    if not waiting:
        return 0
    shown = ', '.join(waiting[:5]) + (f' and {len(waiting) - 5} more' if len(waiting) > 5 else '')
    if override:
        stamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
        clean = ' '.join(override.split())
        print(f'{stamp}\t{task}\t{clean}\t{",".join(waiting)}')
        print(f'top-stream guard: override for task {task} (waiting: {shown})', file=sys.stderr)
        return 0
    print(f"error: spawn refused: top stream {top['name']} has startable queued row(s) {shown}, and task {task} is not in it; "
          f'start a top-stream row first, or pass --top-stream-override "<one-line reason>" (logged to data/top-stream-overrides.log)',
          file=sys.stderr)
    return REFUSED


if __name__ == '__main__':
    sys.exit(main(sys.argv))
