#!/bin/zsh
# =============================================================================
#  refresh.sh — the last link of the USASpending chain. Runs on this Mac only.
#
#  Upstream, outside this repo, two launchd jobs already keep the warehouse
#  current (see /Volumes/AI_DATA/Install-Account-Refresh-Schedule.command):
#     collector (03:15)  -> zips
#     com.dodfm.usaspending-refresh (on zip change, 07:20 backstop)
#                        -> warehouse/accounts/*.parquet
#     refresh-award-warehouse.sh  -> warehouse/contracts|assistance/vintage=*
#  Until 2026-10-13 nothing ran THIS step after them, so the warehouse reached
#  FY2026 P11 and contract vintage 2026-09-06 on 6-7 October while Neon, and
#  the site, stayed on the 19 September load. This script closes that gap:
#
#     warehouse changed? -> migrate -> ETL --step all -> load (controls inside
#     the transaction) -> knowledge index -> verify (next build against Neon)
#     -> Vercel deploy hook, so every page is prerendered against the new load.
#
#  Gate: a digest of the warehouse parquet inventory (name + size + mtime).
#  launchd may fire this many times a day; it does work only when the digest
#  changed, or the last good run is older than DM_MAX_AGE_DAYS (default 7, so
#  exhibits, books and the submission calendar still refresh weekly). It never
#  starts twice within an hour.
#
#  Inside a run, the ETL keeps every step whose sources have not changed and the
#  loader keeps every extract the database already holds, so a retry after a
#  failed build repeats the build and not the extract. The build and the deploy
#  run only when .staging/.unpublished names an extract the site has not been
#  rebuilt on. --force does all of it regardless.
#
#  Usage:
#     scripts/refresh.sh            run only if the warehouse changed
#     scripts/refresh.sh --force    run regardless
#     scripts/refresh.sh --dry      say what it would do, change nothing
#
#  Failure is loud and safe: a critical control rolls the load back and the
#  previous vintage stays published. Any failed step writes
#  /Volumes/AI_DATA/logs/DATAMATTER-REFRESH-ATTENTION.txt and does NOT stamp,
#  so the next fire retries.
# =============================================================================
set -u
setopt pipefail 2>/dev/null

REPO="${0:A:h:h}"
AI=/Volumes/AI_DATA
WH="$AI/data/usaspending/warehouse"
STATE_DIR="$AI/data/usaspending"
STAMP="$STATE_DIR/datamatter_loaded_warehouse.sha"
LASTOK="$STATE_DIR/datamatter_last_ok"
LOG_DIR="${DM_LOG_DIR:-$AI/logs}"
LOG="$LOG_DIR/datamatter-refresh.log"
ATTENTION="$LOG_DIR/DATAMATTER-REFRESH-ATTENTION.txt"
LOCK=/tmp/datamatter-refresh.lock
LAST_TRY=/tmp/datamatter-refresh.last   # outside the watched folder on purpose
MIN_GAP_MIN=60           # never start twice within an hour
QUIET_MIN=15             # a parquet younger than this may still be written
MAX_AGE_DAYS="${DM_MAX_AGE_DAYS:-7}"
MODE="${1:-auto}"

# launchd starts with PATH=/usr/bin:/bin. node, npm, pdftotext and a python
# with pyarrow all live under Homebrew.
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:$PATH"

mkdir -p "$LOG_DIR" 2>/dev/null
say() { print -r -- "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG"; }
attention() {
  { echo "$(date '+%Y-%m-%d %H:%M:%S')  datamatter refresh FAILED at: $1"
    echo "The site still shows the previous load. The next launchd fire retries."
    echo "Log: $LOG"
    echo "Run by hand:  $REPO/scripts/refresh.sh --force"; } > "$ATTENTION"
  say "FAILED $1 — wrote $ATTENTION"
}

if ! /sbin/mount | grep -q "on /Volumes/AI_DATA "; then
  echo "$(date -Iseconds) datamatter-refresh: AI_DATA not mounted; skipping" \
    >> "$HOME/Library/Logs/datamatter-refresh-fallback.log"
  exit 0
fi
cd "$REPO" || exit 1

# ---- never read a warehouse while upstream is writing it ---------------------
for l in /tmp/dodfm-account-pipeline.lock /tmp/dodfm-award-warehouse.lock; do
  if [[ -d "$l" ]]; then
    [[ "$MODE" == "--dry" ]] && say "DRY upstream running ($l)"
    exit 0      # silent: the upstream job's own write will fire us again
  fi
done
if [[ -n "$(find "$WH" -name '*.parquet' -mmin -$QUIET_MIN 2>/dev/null | head -1)" ]]; then
  say "SKIP a warehouse file is younger than ${QUIET_MIN}m; the backstop picks it up"
  exit 0
fi

# ---- has the warehouse changed since the last good load? ---------------------
NFILES=$(find "$WH" -name '*.parquet' -type f 2>/dev/null | wc -l | tr -d ' ')
if [[ "$NFILES" -eq 0 ]]; then
  say "FATAL 0 parquet files under $WH — volume half-mounted or folder moved"
  attention "warehouse not found"; exit 1
fi
FINGERPRINT=$(find "$WH" -name '*.parquet' -type f -not -path '*/_tmp/*' \
                -exec stat -f '%N %z %m' {} \; 2>/dev/null | sort | shasum -a 256 | awk '{print $1}')
PREVIOUS=$(cat "$STAMP" 2>/dev/null || echo none)
AGE_OK=0
if [[ -f "$LASTOK" ]] && [[ -n "$(find "$LASTOK" -mtime -$MAX_AGE_DAYS 2>/dev/null)" ]]; then AGE_OK=1; fi

if [[ "$MODE" == "--dry" ]]; then
  say "DRY warehouse=$FINGERPRINT loaded=$PREVIOUS last_ok_recent=$AGE_OK"
  if [[ "$FINGERPRINT" != "$PREVIOUS" ]]; then say "DRY warehouse changed — would run the full chain"
  elif [[ $AGE_OK -eq 0 ]]; then say "DRY last good run older than ${MAX_AGE_DAYS}d — would run"
  else say "DRY nothing to do"; fi
  exit 0
fi
if [[ "$MODE" != "--force" && "$FINGERPRINT" == "$PREVIOUS" && $AGE_OK -eq 1 ]]; then
  exit 0        # the common case: silent
fi

if [[ "$MODE" != "--force" && -n "$(find "$LAST_TRY" -mmin -$MIN_GAP_MIN 2>/dev/null)" ]]; then
  say "SKIP ran within the last ${MIN_GAP_MIN}m; the 09:40 run picks this change up"
  exit 0
fi

if ! mkdir "$LOCK" 2>/dev/null; then
  say "SKIP another datamatter refresh is running ($LOCK)"; exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT INT TERM
touch "$LAST_TRY"

# ---- tools -------------------------------------------------------------------
PY=""
for c in "${DM_PYTHON:-}" /Volumes/AI_DATA/apps/agent-server/venv/bin/python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 python3; do
  [[ -n "$c" ]] || continue
  if "$c" -c "import pyarrow, openpyxl" 2>/dev/null; then PY="$c"; break; fi
done
if [[ -z "$PY" ]]; then
  say "FATAL no python3 with pyarrow + openpyxl (set DM_PYTHON in the plist)"
  attention "python with pyarrow/openpyxl"; exit 1
fi
command -v node >/dev/null || { attention "node not on PATH"; exit 1; }
command -v pdftotext >/dev/null || say "WARN pdftotext missing — EXH-08 will have no weapons-book roster"

say "=============================================================="
say "datamatter refresh: warehouse $FINGERPRINT (loaded $PREVIOUS) mode=$MODE"
say "  python $PY · node $(node -v)"

step() {           # step <label> <command...>
  local label="$1"; shift
  local t0=$SECONDS from=$(( $(wc -l < "$LOG") + 1 ))
  say "-> $label"
  if ! "$@" >> "$LOG" 2>&1; then
    # Name the cause on the terminal, not just the step: a Neon quota refusal
    # and a broken extract both stop here and need very different responses.
    # Only this step's lines: the log is never trimmed, and searching all of it
    # reported an old failure's cause for a new one (2026-12-30).
    local why=$(tail -n +$from "$LOG" | grep -E '(^|: )(error|Error|[A-Za-z]*Error)( TS[0-9]+)?:' | tail -1)
    [[ -n "$why" ]] && say "   cause: $why"
    attention "$label${why:+ — $why}"; exit 1
  fi
  say "   $label ok in $((SECONDS - t0))s"
}

# A pull can change the package versions; the check below must build with them.
[[ package-lock.json -nt node_modules/.package-lock.json ]] \
  && step "install"      npm ci --no-audit --no-fund
step "migrate"         node scripts/apply_schema.js
"$PY" scripts/check_seeds.py >> "$LOG" 2>&1 \
  || say "WARN a typed figure does not match its knowledge-base document — see NO MATCH in the log"
FORCE=(); FULL=()
[[ "$MODE" == "--force" ]] && { FORCE=(--force); FULL=(--full); }
step "etl"             nice -n 10 "$PY" scripts/etl_analytics.py --step all $FORCE
step "load"            node scripts/load_analytics.js $FULL
step "knowledge-index" "$PY" scripts/etl_knowledge_index.py

UNPUBLISHED="$REPO/.staging/.unpublished"
if [[ "$MODE" != "--force" && ! -s "$UNPUBLISHED" ]]; then
  say "no extract changed — no rebuild, no deploy"
  print -r -- "$FINGERPRINT" > "$STAMP"; touch "$LASTOK"
  rm -f "$ATTENTION" 2>/dev/null
  say "done. stamp updated."
  exit 0
fi
say "rebuilding for: $(sort -u "$UNPUBLISHED" 2>/dev/null | tr '\n' ' ')"

# The load is committed, but pages are static between deploys (revalidate =
# false), so the live site shows it only after the redeploy below: every page is
# prerendered against the new load at build time, where no function timeout
# applies. verify runs the same prerender here first so a page that cannot
# build against the new data is caught on this machine, not on Vercel.
if [[ "${DM_SKIP_VERIFY:-0}" != "1" ]]; then
  step "verify" npm run --silent verify
fi

HOOK=$(sed -nE 's/^[[:space:]]*VERCEL_DEPLOY_HOOK[[:space:]]*=[[:space:]]*"?([^"]+)"?[[:space:]]*$/\1/p' .env.local 2>/dev/null | head -1)
DEPLOYED=0
if [[ -n "$HOOK" ]]; then
  if curl -fsS -X POST "$HOOK" -o /dev/null; then say "-> deploy hook triggered (status only; URL not logged)"; DEPLOYED=1
  else say "WARN deploy hook POST failed — the site keeps the previous load until the next deploy"; fi
else
  say "WARN no VERCEL_DEPLOY_HOOK in .env.local — the site keeps the previous load until the next deploy"
fi

print -r -- "$FINGERPRINT" > "$STAMP"
touch "$LASTOK"
if [[ "$DEPLOYED" == "1" ]]; then
  rm -f "$ATTENTION" "$UNPUBLISHED" 2>/dev/null
else
  # The load succeeded, so the stamp stands and the ETL is not re-run; only the
  # deploy is missing, and .unpublished stays so the next run deploys. To do it
  # now, redeploy from the Vercel dashboard or push any commit.
  { echo "$(date '+%Y-%m-%d %H:%M:%S')  datamatter refresh loaded, but the site was NOT redeployed."
    echo "Pages are static between deploys, so the site still shows the previous load."
    echo "Fix: set VERCEL_DEPLOY_HOOK in .env.local, or redeploy datamatter on Vercel."; } > "$ATTENTION"
fi
say "done. stamp updated."
say "=============================================================="
exit 0
