#!/bin/bash
# The Mac's stats (kind 57, the `oriel-stats/1` link; docs/mac-stats-plan.md): the wire (the kind, the
# ALPN beside the floor's two, the report's JSON and its short keys, the window list's `stats`), the
# Mac's rules (MacStatsPolicy: rates, CPU, memory used, the history, interfaces counted, minutes left,
# where power comes from and when the daemon is registered and asked) and the device's
# (MacStatsDisplay: merging reports, the range, the words).
# Compiled with the files in module.txt as one module (../module.py drops their `import StreamProtocol`).
#   Tests/checks/mac-stats/run.sh             compile and run the check
#   Tests/checks/mac-stats/run.sh --mutants   one-line mutants of the files it checks; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
