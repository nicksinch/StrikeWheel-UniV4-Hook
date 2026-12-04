#!/usr/bin/env bash
# One command: start Anvil, deploy Strikewheel, seed the demo account, open the demo UI.
#   ./ui/demo.sh            (Ctrl-C stops everything)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RPC=http://127.0.0.1:8545
# Anvil account #0: a public, well-known test key. Never use it outside a local chain.
PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

cd "$ROOT"

# Only the listener: plain `lsof -ti tcp:8545` would also match clients (e.g. a browser tab polling the chain).
if lsof -ti tcp:8545 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Stopping whatever is listening on :8545"
  kill $(lsof -ti tcp:8545 -sTCP:LISTEN) || true
  for _ in $(seq 1 25); do lsof -ti tcp:8545 -sTCP:LISTEN >/dev/null 2>&1 || break; sleep 0.2; done
fi

echo "Starting Anvil"
anvil --silent &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT INT TERM
ready=0
for _ in $(seq 1 50); do
  if cast block-number --rpc-url "$RPC" >/dev/null 2>&1; then ready=1; break; fi
  sleep 0.2
done
[ "$ready" = 1 ] || { echo "Anvil did not start on :8545"; exit 1; }

echo "Deploying Strikewheel"
forge script script/01_DeployStrikewheel.s.sol --rpc-url "$RPC" --broadcast --slow --private-key "$PK" >/dev/null
echo "Seeding the demo account"
forge script script/04_DemoSetup.s.sol --rpc-url "$RPC" --broadcast --slow --private-key "$PK" >/dev/null
cast rpc evm_snapshot --rpc-url "$RPC" | tr -d '"' > deployments/31337.snapshot
echo "Deployment: $(tr -d '\n ' < deployments/31337.json)"

if [ "${SETUP_ONLY:-0}" = "1" ]; then
  echo "SETUP_ONLY=1: Anvil keeps running; press Ctrl-C to stop."
  wait $ANVIL_PID
fi

# A dev server left over from an earlier run holds Vite's per-project lock; stop it (only this project's).
for pid in $(pgrep -f "$ROOT/ui/node_modules/.*vite" || true); do
  echo "Stopping the previous demo page (pid $pid)"
  kill "$pid" 2>/dev/null || true
done

pnpm --dir ui install --frozen-lockfile >/dev/null 2>&1 || pnpm --dir ui install
pnpm --dir ui dev --open
