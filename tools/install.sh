#!/bin/sh
# tools/install.sh -- copy the mod into a norns dust.
#
#   ./tools/install.sh                     # find the dust ($HOME/dust or the desktop's Grey Area)
#   ./tools/install.sh /path/to/dust       # or say where
#
# What lands in the dust, and why:
#   code/mft_arc/lib/       the mod itself; norns loads <mod>/lib/mod.lua
#   code/mft_arc/test/      `lua test/run.lua` works on the device; NOT listed as a script
#   code/mft_arc/docs/      same, and SYSTEM > SELECT skips it
#   code/mft_arc/README.md
#   code/mft_arc_test/mft_arc_test.lua
#
# What must NOT land in the dust: scripts/ and tools/. SYSTEM > SELECT lists every *.lua
# under dust/code except paths matching /(lib|data|crow|test|docs)/ (lua/core/menu/select.lua:62),
# so those two folders showed up as two extra "scripts" that do not run. They stay in the
# repo, where nothing scans them.
#
# The mod is loaded once at startup (lua/core/startup.lua:125): restart the norns afterwards.

set -e

SRC=$(cd "$(dirname "$0")/.." && pwd)

DUST=${1:-}
if [ -z "$DUST" ]; then
  if [ -d "$HOME/dust/code" ]; then
    DUST="$HOME/dust"
  elif [ -d "$HOME/Documents/Grey Area/code" ]; then
    DUST="$HOME/Documents/Grey Area"
  else
    echo "no dust found: pass its path, e.g. $0 /home/we/dust" >&2
    exit 1
  fi
fi

echo "repo: $SRC"
echo "dust: $DUST"

mkdir -p "$DUST/code/mft_arc" "$DUST/code/mft_arc_test" "$DUST/data/mft_arc"

rsync -a --delete \
  --exclude '.git' --exclude '.venv' --exclude '__pycache__' --exclude '*.pyc' \
  --exclude '.DS_Store' --exclude '/scripts' --exclude '/tools' --exclude 'BRIEF*.md' \
  "$SRC/" "$DUST/code/mft_arc/"

# rsync keeps excluded paths that are already there: remove what an older copy left behind
rm -rf "$DUST/code/mft_arc/scripts" "$DUST/code/mft_arc/tools"

cp "$SRC/scripts/mft_arc_test.lua" "$DUST/code/mft_arc_test/mft_arc_test.lua"

# Enabled mods live in dust/data/system.mods, which is a Lua table (`return { "a", "b" }`),
# loaded with tabutil.load. Rewriting a Lua file from a shell script is how you corrupt it, so
# check and tell instead of guessing.
if [ -f "$DUST/data/system.mods" ] && grep -q 'mft_arc' "$DUST/data/system.mods"; then
  echo "mft_arc already enabled in data/system.mods"
else
  echo "NOTE: mft_arc is not in $DUST/data/system.mods yet."
  echo "      enable it in SYSTEM > MODS (encoder 3), or add \"mft_arc\" to the table in that file."
fi

echo
echo "installed. on the norns: SYSTEM > RESTART, then look for"
echo "  loading mod: mft_arc (mft_arc/lib/mod)"
echo "  mft_arc: 4 virtual arcs, 4 wired to vports"
echo "and MFT_ARC 1..4 in SYSTEM > DEVICES > ARC."
echo "settings: PARAMETERS > MOD - MFT ARC.   tests: lua $DUST/code/mft_arc/test/run.lua"
