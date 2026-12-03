#!/usr/bin/env bash
# One command: start Anvil, deploy Strikewheel, seed the demo account, open the demo UI.
#   ./ui/demo.sh            (Ctrl-C stops everything)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RPC=http://127.0.0.1:8545
# Anvil account #0: a public, well-known test key. Never use it outside a local chain.
PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

cd "$ROOT"

if lsof -ti tcp:8545 >/dev/null 2>&1; then
  echo "Stopping whatever is listening on :8545"
  kill $(lsof -ti tcp:8545) || true
  sleep 1
fi

echo "Starting Anvil"
anvil --silent &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT INT TERM
for _ in $(seq 1 50); do
  cast block-number --rpc-url "$RPC" >/dev/null 2>&1 && break
  sleep 0.2
done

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

pnpm --dir ui install --frozen-lockfile >/dev/null 2>&1 || pnpm --dir ui install
pnpm --dir ui dev --open
