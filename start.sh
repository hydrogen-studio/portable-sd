#!/usr/bin/env bash
# Starts the generator and opens your browser. Press Ctrl+C in this window to stop.
cd "$(dirname "$0")" || exit 1
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required (it is preinstalled on most Linux systems)."; exit 1
fi
exec python3 server.py
