#!/bin/bash
# clog.sh NAME [pattern] -> all RustDesk log files + stdout logs of the container user, optionally grepped
. $(dirname $0)/env.sh
if [ -n "$2" ]; then X $1 "cat \$HOME/logs/*.log \$(find \$HOME/.local/share/logs/RustDesk -name '*.log' 2>/dev/null) 2>/dev/null | grep -a -E '$2'" | redact
else X $1 "cat \$HOME/logs/*.log \$(find \$HOME/.local/share/logs/RustDesk -name '*.log' 2>/dev/null) 2>/dev/null" | redact; fi
