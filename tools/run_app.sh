#!/bin/zsh
# Test-run the built app for N seconds, screenshot its window at given times, then quit it gracefully.
# usage: run_app.sh <app> <outdir> [seconds=30] [shot-seconds...]   (extra player args via $ARGS)
zmodload zsh/datetime
APP="$1"; R="$2"; DUR=${3:-30}; shift 3 2>/dev/null; SHOTS=(${@:-15 28})
T="${0:A:h}"; mkdir -p "$R"
[[ -x "$T/winid" ]] || swiftc -O "$T/winid.swift" -o "$T/winid"
"$APP/Contents/MacOS/AokanaEXTRA2" ${=ARGS} > "$R/stdout.txt" 2>&1 &
pid=$!; echo "pid $pid"; start=$EPOCHSECONDS
typeset -A done_shot
while kill -0 $pid 2>/dev/null && (( EPOCHSECONDS - start < DUR )); do
  sleep 0.5; el=$(( EPOCHSECONDS - start ))
  for s in $SHOTS; do
    if (( el >= s )) && [[ -z ${done_shot[$s]} ]]; then
      done_shot[$s]=1; wid=$("$T/winid" $pid | head -1); echo "t=$el window: ${wid:-none}"
      [[ -n $wid ]] && screencapture -x -o -l ${wid%% *} "$R/shot_${s}s.png" && echo "shot $R/shot_${s}s.png"
    fi
  done
done
if kill -0 $pid 2>/dev/null; then
  kill $pid; for i in {1..10}; do kill -0 $pid 2>/dev/null || break; sleep 0.5; done
  kill -0 $pid 2>/dev/null && kill -9 $pid && echo "force-killed"
  echo "stopped after ${DUR}s (still running = no crash)"
else wait $pid; echo "EXITED by itself after $(( EPOCHSECONDS - start ))s, code $?"; fi
