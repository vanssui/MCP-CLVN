#!/bin/bash
# One-click launcher; all installation operations require UI approval.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo 'MCP CLVN Desktop currently supports macOS.' >&2
  exit 2
fi
if [[ ! -d "$ROOT/MCP CLVN.app" ]]; then
  echo 'MCP CLVN.app is missing from the release.' >&2
  exit 2
fi
/usr/bin/open "$ROOT/MCP CLVN.app"
echo 'Use the First Connection wizard in MCP CLVN to finish setup.'
