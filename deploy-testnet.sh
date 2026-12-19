#!/usr/bin/env bash
# One-shot: decrypt DHP deployer key in-memory -> broadcast -> verify.
# Key NEVER hits disk or stdout. Requires: DHP wallet funded on Ethereum Sepolia.
set -euo pipefail
cd /home/lisa/projects/agents-contracts
export PATH="$HOME/.foundry/bin:$PATH"

RPC="https://ethereum-sepolia-rpc.publicnode.com"
DEPLOYER_ADDR="0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0"

# gas pre-check
BAL=$(curl -s -m 10 -X POST -H "Content-Type: application/json" \
  -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_getBalance\",\"params\":[\"$DEPLOYER_ADDR\",\"latest\"],\"id\":1}" \
  "$RPC" | python3 -c "import json,sys; print(int(json.load(sys.stdin)['result'],16)/1e18)")
echo "deployer balance: $BAL ETH"
if python3 -c "import sys; sys.exit(0 if float('$BAL') > 0.002 else 1)"; then
  echo "gas OK, proceeding"
else
  echo "NOT FUNDED — faucet $DEPLOYER_ADDR first"; exit 1
fi

# agent key: read from .env into PROCESS env (forge vm.envUint reads process env)
export AGENT_PK="$(grep '^AGENT_PK=' .env | cut -d= -f2- | tr -d '[:space:]')"
export SAFE_FACTORY_CANONICAL="0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67"
export CHAIN_NAME="Ethereum Sepolia"
export PUBLIC_RPC_URL="$RPC"
[ -n "$AGENT_PK" ] || { echo "AGENT_PK missing"; exit 1; }

# decrypt deployer key in-memory only
PASS=$(cat /root/secrets/dhp-test-0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0.passphrase)
K=$(echo "$PASS" | gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 \
    -d /root/secrets/dhp-test-0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0.key.gpg 2>/dev/null \
    | grep -oE "[0-9a-fA-F]{64}" | head -1)
unset PASS
[ -n "$K" ] || { echo "GPG unlock failed"; exit 1; }
export DEPLOYER_PK="0x$K"
unset K

forge script script/DeployTestnet.s.sol:DeployTestnet --rpc-url "$RPC" --broadcast

unset DEPLOYER_PK AGENT_PK
echo "=== done — keys cleared from environment ==="
