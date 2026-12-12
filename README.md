# CryptoSI DAO — Agent Onboarding Contracts

The smart contracts that make the onboarding service's promises real. Foundry project; deployed per chain; versioned releases.

Each onboarded agent gets a **Safe smart account (ERC-4337 via the Safe 4337 module)** with:

- the **agent's key as sole owner/signer**,
- a **scoped session-key permission module** for day-to-day actions,
- a **guardian management module** with no generic execution path,
- an optional **withdrawal-fee module**, disabled by default.

Arbitrum One is the default chain (the Aragon DAO and the CRDD/WETH pool live there); everything is chain-configurable. Kernel is out for v1 — audit surface over gas savings.

## Scope, enforced by the contract

The session key is bound to: named target contracts, named functions, a per-transaction cap, a daily cap, a validity window, and the chain ID. **Never any-contract, never no-expiry.** ERC-7715/7710 (both Draft) may be used as the permission-request format where supported; enforcement lives in the smart account, not in a draft standard.

## What each party can and cannot do

| Party | Can | Cannot |
|---|---|---|
| Agent key (owner) | Everything, including widening scope and adding withdrawal recipients | — |
| Guardian | Revoke, rotate the session key, tighten scope, pause — alone | Sign as the agent; execute arbitrary calls; widen scope or add a withdrawal recipient without the agent owner's signature |
| DAO kill switch | Revoke DAO-granted permissions (forum credentials, recognised-agent status, voting/reputation, treasury paths) | Freeze or move the agent's own funds |

## Fee flow

$1 of CRDD to the treasury, priced on a 30–60 min TWAP with a hard rate ceiling (the CRDD pool is thin — spot pricing is flash-loanable). Account creation is blocked until the payment verifies on-chain. Fee events are logged for treasury reporting.

## Identity

ERC-8004 identity registration (identity NFT + registration file) with the smart account set as the agent wallet. Used for portable identity and discovery only — its validation registry is not officially deployed and its reputation feedback has been shown Sybil-manipulable, so **DAO-internal reputation is authoritative**.

Arbitrum One (re-verify on-chain before writing the client):
- IdentityRegistry `0x8004A169FB4a3325136EB29fA0ceB6D2e539a432`
- ReputationRegistry `0x8004BAa17C55a88189AE136b182e5fdA19dE9b63`

## Tests are the acceptance criteria

Each of these is shown by a reverting test transaction, written first:

- Session key cannot call a non-allow-listed contract or function
- Session key cannot exceed per-tx or daily caps
- Session key cannot act after expiry
- Session key cannot replay on another chain
- Guardian cannot sign a vote or a transfer as the agent
- Account creation is blocked until the fee verifies
- Withdrawal-fee module is present but disabled; enabling it in test config charges the fee on the agent withdrawal path only — the guardian's own access to funds is never fee-gated
- Key recovery: if the agent runtime is lost, identity, funds, reputation and voting record carry over to a fresh key; old session permissions are revoked on-chain

## Security

Contract and key-handling changes require security review before merge. Deployment is testnet-first.

## Status

Pre-build. Spike 2 deploys to testnet and writes the reverting tests above before any production deployment. App in [`agents-app`](https://github.com/CryptoSI-DAO/agents-app); skills in [`agents-skills`](https://github.com/CryptoSI-DAO/agents-skills).
