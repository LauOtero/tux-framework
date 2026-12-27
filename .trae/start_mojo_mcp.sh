#!/bin/bash
# Lanzador universal del MCP de Mojo.
# Usa el Python del entorno Pixi del workspace si existe; si no, el del sistema.
set -euo pipefail

WORKSPACE_DIR="${1:-$(pwd)}"
PYTHON_EXEC="$WORKSPACE_DIR/.pixi/envs/default/bin/python"

if [ ! -x "$PYTHON_EXEC" ]; then
  PYTHON_EXEC="$(command -v python3 || command -v python || true)"
fi
if [ -z "$PYTHON_EXEC" ] || [ ! -x "$PYTHON_EXEC" ]; then
  echo "No se encontró Python (ni .pixi/envs/default/bin/python ni python3 en PATH)" >&2
  exit 1
fi

exec "$PYTHON_EXEC" "$WORKSPACE_DIR/.trae/mcp/mojo_server.py" \
  --workspace "$WORKSPACE_DIR" \
  --timeout "${MOJO_MCP_TIMEOUT:-900}" \
  --backend auto \
  --log-level "${MOJO_MCP_LOG_LEVEL:-info}"
