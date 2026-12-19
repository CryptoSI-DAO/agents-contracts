#!/usr/bin/env bash
# 2-of-2 target widening on live module: agent signs, guardian broadcasts.
# Keys in-memory only. Env: none required (all values baked/derived).
set -euo pipefail
cd /home/lisa/projects/agents-contracts
export PATH="$HOME/.foundry/bin:$PATH"

RPC="https://ethereum-sepolia-rpc.publicnode.com"
export MODULE="0x9De60C8a7E0C64C5ff434A8b942F880c4d6440fA"
export WIDEN_TARGET="0x0B172a4E265AcF4c2E0aB238F63A44bf29bBd158"

export AGENT_PK="$(grep '^AGENT_PK=' .env | cut -d= -f2- | tr -d '[:space:]')"
[ -n "$AGENT_PK" ] || { echo "AGENT_PK missing"; exit 1; }

PASS=$(cat /root/secrets/dhp-test-0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0.passphrase)
K=$(echo "$PASS" | gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 \
    -d /root/secrets/dhp-test-0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0.key.gpg 2>/dev/null \
    | grep -oE "[0-9a-fA-F]{64}" | head -1)
unset PASS
[ -n "$K" ] || { echo "GPG unlock failed"; exit 1; }
export GUARDIAN_PK="0x$K"
unset K

forge script script/SignAndWiden.s.sol:SignAndWiden --rpc-url "$RPC" --broadcast

unset AGENT_PK GUARDIAN_PK
echo "=== widen done — keys cleared ==="
