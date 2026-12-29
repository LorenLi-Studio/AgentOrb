#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -d "build/AgentOrb Monitor.app" ]] || ! /usr/bin/lipo -archs "build/AgentOrb Monitor.app/Contents/MacOS/AgentOrbMonitor" | grep -qw "$(uname -m)"; then
  ./build.command
fi
exec /usr/bin/python3 ./installer.py install "$@"
