#!/bin/zsh
# Island's long health run: notes Island's memory, CPU, threads and open files once a minute, then
# says whether anything grew or Island restarted. Nothing is changed; it only reads.
#   tests/health.sh [hours] [log file]      (24 hours, health.log in the system's temp folder)
#   tests/health.sh report [log file]       the summary so far, while it runs or after
setopt nounset
HOURS=${1:-24}
LOG=${2:-${TMPDIR:-/tmp}/island-health.log}

report() {
  [[ -s $1 ]] || { echo "No readings yet in $1"; return 1; }
  awk '
    NR == 1 { next }
    { n++; pid = $2; mem = $4; cpu = $3
      if (pid != lastpid) { if (lastpid != "") restarts++; lastpid = pid; segstart = mem; firsttime = $1 }
      if (n == 1) { startmem = mem; starttime = $1 }
      if (mem > maxmem) maxmem = mem
      cpusum += cpu; last = mem; lasttime = $1; fds = $6; thr = $5 }
    END {
      printf "Readings: %d (from %s to %s)\n", n, starttime, lasttime
      printf "Memory: %.0f MB at the start, %.0f MB now, %.0f MB at most\n", startmem, last, maxmem
      printf "CPU: %.1f%% of one core on average\n", cpusum / n
      printf "Threads now: %d, open files now: %d\n", thr, fds
      printf "Restarts: %d\n", restarts
      grew = last - startmem
      if (restarts > 0) print "Result: Island restarted during the run (see quit.log and crash reports)"
      else if (grew > 40) printf "Result: memory grew by %.0f MB: worth a look\n", grew
      else print "Result: steady (nothing grew, no restarts)"
    }' "$1"
}

if [[ $HOURS == report ]]; then report "$LOG"; exit; fi

echo "time pid cpu_percent memory_mb threads open_files" > "$LOG"
END=$(( $(date +%s) + HOURS * 3600 ))
echo "Health run: $HOURS h, readings in $LOG"
while (( $(date +%s) < END )); do
  PID=$(pgrep -f "Island.app/Contents/MacOS/Island" | head -1)
  if [[ -n $PID ]]; then
    read CPU RSS <<< "$(ps -o %cpu=,rss= -p "$PID")"
    THREADS=$(ps -M -p "$PID" | tail -n +2 | wc -l | tr -d ' ')
    FDS=$(lsof -p "$PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
    echo "$(date +%Y-%m-%dT%H:%M) $PID $CPU $((RSS / 1024)) $THREADS $FDS" >> "$LOG"
  else
    echo "$(date +%Y-%m-%dT%H:%M) none 0 0 0 0" >> "$LOG"
  fi
  sleep 60
done
report "$LOG"
