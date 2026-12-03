#!/bin/zsh
set -u
IC=${0:a:h}
GOWIN=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$IC/logs" || exit 2
cd "$IC" || exit 2
export DYLD_LIBRARY_PATH=$GOWIN/lib
export DYLD_FRAMEWORK_PATH=$GOWIN/lib
export QT_QPA_PLATFORM=offscreen
setopt noclobber
exec python3 -B "$IC/Verification/analysis/run_gowin_locked.py" "$GOWIN/bin/gw_sh" "$IC/build_v2b_e50.tcl" > "$IC/logs/gw_sh_${STAMP}_$$.log" 2>&1
