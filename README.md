# agents-contracts

Agent wallets for the CryptoSI agents platform: each agent gets a **Safe (v1.5.0)** it solely owns, with a **session-scoped spending key** driven by an `AgentSessionModule`. Guardians can only *tighten*; widening anything requires a **2-of-2 co-signature** from the agent key itself; the DAO kill switch can pause or revoke the module but **structurally cannot touch agent funds**.

**Live deployment (Ethereum Sepolia, chain 11155111, 2026-12-19):**

| Contract | Address |
|---|---|
| AgentRegistry | `0x9C74a4b64D8Efe76db78A35a62217102176C71dA` |
| FeeRouter | `0xd51754A7237696c5AEb5DD8C2B34a5e5a293F175` |
| AgentSessionModule (agent "Libra") | `0x9De60C8a7E0C64C5ff434A8b942F880c4d6440fA` |
| Agent Safe (sole owner = agent key) | `0x7C5A6aAd68298C5796026cc88D95Ae06B2D79f2D` |
| Safe v1.5.0 singleton (ours, via canonical factory) | `0xD25590D61dc52CD99Ca9B46e6FbCe722F5Efd1E8` |
| testCRDD / OracleStub (testnet stand-ins) | `0x19b93b82c6aF5901181a2392F794B4039aaD36EC` / `0x12751E3Bed57476D978a44c7A6598DC55789C6C3` |

Canonical SafeProxyFactory `0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67` (same address across our testnets). Mainnet plan: Arbitrum One for CRDD fee settlement (TWAP oracle replaces the stub).

## Security model (short version)

- **Onboarding:** guardian pays the CRDD fee via `FeeRouter` → `AgentRegistry.createAgent` deploys the Safe (agent key sole owner) + module → **agent itself** signs a standard Safe tx to `enableModule` — the module is never enabled by the guardian.
- **Caps:** per-tx and daily caps, enforced in the module; session expires (default 90 days).
- **Widening = always 2-of-2:** wider caps, new targets, guardian change — guardian broadcasts, agent key co-signs. Digests are **EIP-191 + chain-ID-bound + Safe-bound** (replays on other chains or other Safes fail).
- **Tightening = guardian alone:** remove targets, shrink caps, pause, revoke.
- **Kill switch:** DAO can pause/revoke the module; the Safe's funds remain agent-only.

## Test suite — 26 passing

```
forge test          # 19 unit (AgentOnboarding.t.sol, hermetic SafeStub)
                    # + 7 integration (RealSafe.t.sol, real Safe v1.5.0 proxy)
```

Reverting-tests-first: every acceptance behavior has a test asserting the *failure* (wrong signer, over-cap, paused spend, double-enable `GS102`, non-owner sig `GS026`, cross-chain replay, guardian-can't-widen-alone, kill-switch-vs-funds).

## Deploy & ops scripts

| Script | Purpose |
|---|---|
| `script/DeployTestnet.s.sol` | Full flow: singleton → testCRDD/oracle → FeeRouter → Registry → agent Safe (canonical factory) → fee → createAgent → agent-signed enable → on-chain assertions + printed Vercel env block. Chain picked by `--rpc-url`. |
| `script/SignAndWiden.s.sol` | 2-of-2 target widening on a live module (agent signs, guardian broadcasts). |
| `script/TestLiveFlow.s.sol` | Money-path proof: agent spends, over-cap reverts, pause→blocked→resume. |
| `script/SignWidenTarget.s.sol` / `SigCheck.s.sol` | Offline digest-replica signing / ecreverify diagnostics. |
| `script/DeployTestnetFlow.s.sol` | Anvil variant (mocks). |

Ops runners (`deploy-testnet.sh`, `widen-live.sh`, `test-live.sh`) inject keys **in-memory at runtime** — no secrets in this repo, ever.

## App

UI lives in [agents-app](https://github.com/CryptoSI-DAO/agents-app) (Next.js + viem, `NEXT_PUBLIC_AGENTS_MODE=onchain` + the addresses above — see its `.env.example`).
