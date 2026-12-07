#!/usr/bin/env bash
# Usage: worker.sh start <task-id> <base-ref> <prompt-file>
#        worker.sh wait <task-id>
#        worker.sh stop <task-id>
#        worker.sh clean <task-id>
# Runs each implementer as a named Herdr terminal so it is visible and attachable.
# start: create .trees/<task-id> on branch factory/<task-id> and run one
#        copilot --yolo -p implementer in Herdr terminal sf-<repo>-<task-id>,
#        with the caller's PATH (Herdr does not pass the caller's environment).
# wait:  block until the worker stops; print its exit code. Re-run on timeout.
# stop:  end the worker and all its subprocesses; keeps the worktree.
# clean: after integration, save the terminal history to .trees/<task-id>.log,
#        remove the terminal, worktree, merged branch and prompt.
#        Refuses running workers, dirty trees and unmerged branches.
set -euo pipefail

usage() { echo "usage: $0 start <task-id> <base-ref> <prompt-file> | wait|stop|clean <task-id>" >&2; exit 2; }
[ $# -ge 2 ] || usage
command -v hc >/dev/null || { echo "hc (Herdr) not found; use soft-factory-v3 without Herdr" >&2; exit 2; }
cmd=$1 task=$2
root=$(git rev-parse --show-toplevel)
cd "$root"
tree=".trees/$task" log=".trees/$task.log"
name=$(printf 'sf-%s-%s' "$(basename "$root")" "$task" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_-' '-' | cut -c1-32)
state() { hc get "$name" --json 2>/dev/null | sed -n 's/.*"state":"\([a-z]*\)".*/\1/p'; }

case $cmd in
start)
  [ $# -eq 4 ] || usage
  base=$3 prompt=$4
  [ -f "$prompt" ] || { echo "prompt not found: $prompt" >&2; exit 2; }
  [ -z "$(state)" ] || { echo "terminal $name exists; reconcile it before redispatch" >&2; exit 1; }
  [ -e "$tree" ] && { echo "$tree exists; reconcile it before redispatch" >&2; exit 1; }
  mkdir -p .trees
  exclude="$(git rev-parse --git-common-dir)/info/exclude"
  grep -qxF '.trees/' "$exclude" 2>/dev/null || echo '.trees/' >> "$exclude"
  git worktree add -q -b "factory/$task" "$tree" "$base"
  hc run --bg --outlive-parent --no-notify --name "$name" --cwd "$root/$tree" \
    --label factory=worker --label task="$task" \
    -- env PATH="$PATH" copilot --yolo -p "$(cat "$prompt")" >/dev/null
  echo "task=$task tree=$tree branch=factory/$task base=$(git rev-parse "$base") terminal=$name"
  ;;
wait)
  [ -n "$(state)" ] || { echo "no terminal $name" >&2; exit 1; }
  hc wait "$name" --json --timeout 600 >/dev/null || true
  if [ "$(state)" = live ]; then echo "worker $task still running"; exit 3; fi
  hc get "$name" --json | sed -n 's/.*"exit_code":\([-0-9a-z]*\).*/exit_code=\1/p'
  ;;
stop)
  [ "$(state)" = live ] || { echo "worker $task not running"; exit 0; }
  hc kill "$name" >/dev/null
  echo "stopped $task ($name); worktree kept"
  ;;
clean)
  [ "$(state)" = live ] && { echo "worker $task still running; stop it first" >&2; exit 1; }
  if [ -e "$tree" ]; then
    [ -z "$(git -C "$tree" status --porcelain)" ] || { echo "$tree has uncommitted work" >&2; exit 1; }
  fi
  if git show-ref -q --verify "refs/heads/factory/$task" && ! git merge-base --is-ancestor "factory/$task" HEAD; then
    echo "factory/$task not merged into HEAD; integrate first" >&2; exit 1
  fi
  if [ -n "$(state)" ]; then hc read "$name" --lines 100000 > "$log" 2>&1 || true; hc rm "$name" >/dev/null; fi
  [ -e "$tree" ] && git worktree remove "$tree"
  git show-ref -q --verify "refs/heads/factory/$task" && git branch -d "factory/$task" >/dev/null
  rm -f ".trees/$task.prompt.md"
  echo "cleaned $task; kept $log"
  ;;
*) usage ;;
esac
