#!/usr/bin/env bash
# heavy_jobs <extended regex>: prints one "pid command" line for every RUNNING heavy job whose command line matches the pattern, and
# nothing when there is none. One heavy job at a time on this Mac (two at once have ended in kernel panics), so script/build-site.sh
# and script/coverage.sh source this file and refuse to start while one runs.
#
# NOT a job:
#   - a `lockf` process: a job WAITING for the machine's lock only names the tool in its command line, and the one HOLDING the lock
#     shows its job as a process of its own;
#   - a shell (zsh, bash, sh) whose command line merely names a tool: an agent's wait loop, a wrapper, a here-document.
# The decision is made per PROCESS, by the program it is, never by lines of text: a shell's command line can run over many lines, and
# a filter by line let those lines through. On 2026-11-27 a sleeping `zsh -c "... until grep 'forge test' ..."` stopped both scripts.
#
#   bash script/heavy-jobs.sh --self-test    a real program that names the tool is listed; a shell that names it is not
heavy_jobs() {
  local pid prog
  for pid in $(pgrep -f "$1" 2>/dev/null); do
    prog="$(ps -o ucomm= -p "$pid" 2>/dev/null | tr -d ' ')" || continue
    case "$prog" in zsh | -zsh | bash | -bash | sh | -sh | lockf | pgrep | ps | "") continue ;; esac
    echo "$pid $(ps -o args= -p "$pid" 2>/dev/null | head -1 | cut -c1-160)"
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = "--self-test" ]; then
  /bin/sh -c 'sleep 20; : forge test --match-path only-named' &
  shell_pid=$!
  perl -e 'sleep 20' 'forge test --match-path a-real-program' &
  program_pid=$!
  sleep 1
  out="$(heavy_jobs 'forge (test|build|script)')"
  kill "$shell_pid" "$program_pid" 2>/dev/null
  wait "$shell_pid" "$program_pid" 2>/dev/null
  if ! echo "$out" | grep -q "^$program_pid "; then echo "self-test FAILED: a real program that names the tool was not listed"; exit 1; fi
  if echo "$out" | grep -q "^$shell_pid "; then echo "self-test FAILED: a shell that only names the tool was listed"; exit 1; fi
  echo "self-test ok: the program is listed, the shell that names it is not"
  exit 0
fi
