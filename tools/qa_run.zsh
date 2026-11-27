#!/bin/zsh
# QA run of a built app with isolated saves: launch, sample GPU/CPU, screenshot the game window (Metal HUD on), quit.
# usage: qa_run.zsh <outdir> <App.app> <quit-second> [player/defaults args, e.g. -LimitFrameRate NO]
# env: ACTIONS  extra AOKANA_TEST_ACTIONS steps, "sec:selector:" joined by ';' (toggleFrameLimit:, ToggleFullscreen:,
#               toggleFullScreen: = the green button's path)
#      SHOTS    seconds to screenshot the game window (default "12 22"); MENUSHOT = seconds to also shoot the menu bar
#      SAMPLE   "from to" seconds for the GPU/CPU sample (default "12 22")
# Saves, mount and logs go to <outdir>/apphome (the user's system.dat is copied in for their settings). Unity's PlayerPrefs
# (window mode, size, session count) still change in the real domain: `defaults export io.github.aokana.extra2.macos`
# first, and import it back (then `defaults delete … LimitFrameRate`) once the session count shows only your runs.
# terminate: opens the game's own 「要结束游戏吗？」 dialog, so the run ends with SIGTERM 15 s after it.
zmodload zsh/datetime
R=$1; APP=$2; QUIT=$3; shift 3
T=${0:A:h}
for x in winall screenlock; do [[ -x "$T/$x" ]] || swiftc -O "$T/$x.swift" -o "$T/$x" || exit 1; done
"$T/screenlock" | grep -q 'screenLocked: 0' && "$T/screenlock" | grep -q 'displayAsleep: 0' \
  || { echo "screen locked or display asleep: Unity would stall"; exit 1; }
pgrep -f 'MacOS/AokanaEXTRA2' > /dev/null && { echo "the game is already running"; exit 1; }
mkdir -p "$R/apphome/SaveData"
cp -p "$HOME/Library/Application Support/AokanaEXTRA2/SaveData/system.dat" "$R/apphome/SaveData/"
SHOTS=(${=SHOTS:-12 22}); SAMPLE=(${=SAMPLE:-12 22})
cpu() { ps -o time= -p $1 | awk -F'[:.]' '{ if (NF==3) print $1*60+$2+$3/100; else print $1*3600+$2*60+$3+$4/100 }'; }
gamewin() { "$T/winall" $1 | awk '/layer=0/ { split($6, wh, "x"); a = wh[1]*wh[2]; if (a > best) { best = a; id = $1 } } END { sub("id=", "", id); print id }'; }
A="${ACTIONS:+$ACTIONS;}${QUIT}:terminate:"
AOKANA_HOME="$R/apphome" AOKANA_TEST_ACTIONS="$A" MTL_HUD_ENABLED=1 "$APP/Contents/MacOS/AokanaEXTRA2" "$@" > "$R/stdout.txt" 2>&1 &
pid=$!; start=$EPOCHREALTIME; echo "pid $pid actions $A"
typeset -A done; t0=
while kill -0 $pid 2>/dev/null; do
  el=$(( EPOCHREALTIME - start ))
  if [[ -z $t0 ]] && (( el >= SAMPLE[1] )); then g0=$(python3 -I "$T/gpu_time.py" $pid); c0=$(cpu $pid); t0=$EPOCHREALTIME; fi
  if [[ -n $t0 && -z ${done[s]} ]] && (( el >= SAMPLE[2] )); then
    done[s]=1; g1=$(python3 -I "$T/gpu_time.py" $pid); c1=$(cpu $pid); t1=$EPOCHREALTIME
    python3 -c "import sys; g0,g1,c0,c1,t0,t1=map(float,sys.argv[1:]); dt=t1-t0; print(f'GPU busy {100*(g1-g0)/1e9/dt:.1f}%  CPU {100*(c1-c0)/dt:.1f}%  over {dt:.1f}s')" $g0 $g1 $c0 $c1 $t0 $t1
  fi
  for s in $SHOTS; do
    if [[ -z ${done[$s]} ]] && (( el >= s )); then
      done[$s]=1; wid=$(gamewin $pid); "$T/winall" $pid | awk -v w="id=$wid" '$1 == w' | sed "s/^/t=$s /"
      [[ -n $wid ]] && screencapture -x -o -l $wid "$R/shot$s.png"
      [[ " $MENUSHOT " == *" $s "* ]] && screencapture -x -R0,0,1728,40 "$R/menubar$s.png"
    fi
  done
  (( el > QUIT + 15 )) && { echo "no exit 15 s after terminate: (quit dialog), killing"; kill $pid; sleep 2; kill -9 $pid 2>/dev/null; break; }
  sleep 0.25
done
wait $pid 2>/dev/null; echo "exit code $? after $(printf %.1f $(( EPOCHREALTIME - start ))) s"
grep -E '\[AokanaMac\]|RecreateSurface|Exception' "$R/apphome/Logs/Player.log" | head -40
