# ChainFlow — Reactive Omni Wallet Autopilot

> **Reactive Omni Buildathon · Track:** *Set It and Forget It*  
> **Testnets Only:** Base Sepolia (`84532`) ↔ Reactive Lasna (`5318007`)

ChainFlow is a non-custodial wallet autopilot. Users approve `FlowVault` once and configure **Split**, **Goal**, or **Guard** flows in `FlowRegistry`. From that moment on, `ChainFlowReactive` (deployed on Reactive Lasna using `reactive-lib-omni v0.1.0`) monitors token transfers and triggers cross-chain callbacks autonomously—no off-chain keepers, cron servers, or backend required.

---

## 1. Problem

Everyday on-chain wallets are passive:
- Incoming payouts sit idle until manually split across savings, taxes, or yield buckets.
- Savings targets require constant manual tracking so you don't over-allocate once a goal is filled.
- If a hot key is compromised or a malicious approval drains tokens, nothing reacts automatically on-chain to pause automations and sweep remaining reachable funds to cold storage.

Existing automation requires either handing custody to a smart-account vault or running centralized off-chain bots. ChainFlow keeps 100% of tokens in the user's EOA until an event fires, and replaces bots with **Reactive Omni** smart contracts.

---

## 2. Architecture

```mermaid
flowchart LR
    U["User Wallet (Base Sepolia 84532)"] -->|"1. ERC-20 approve(FlowVault)"| T["ERC-20 / Mock USDC (cfUSD)"]
    U -->|"2. createFlow / pause / resume / delete"| R["FlowRegistry (Base Sepolia)"]
    R -->|"FlowCreated / Updated / Deleted / SafeAddressChanged"| SYS["Omni System Contract (0x8888...8888, Lasna 5318007)"]
    T -->|"Transfer(to=owner) or Transfer(from=owner)"| SYS
    CRON["Legacy Cron Emitter (0x000...fffFfF)"] -.->|"Optional Cron Heartbeat"| SYS
    SYS -->|"onlySystem: react(LogRecord)"| CR["ChainFlowReactive (Lasna 5318007)"]
    CR -->|"Dynamic SYSTEM.subscribe / unsubscribe"| SYS
    CR -->|"SYSTEM.requestCallbackV_1_0"| SYS
    SYS -->|"Injects rvmSender as arg 0"| CP["Base Sepolia Callback Proxy (0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6)"]
    CP -->|"executeSplit / lockdown"| V["FlowVault (Base Sepolia)"]
    V -->|"safeTransferFrom (non-custodial)"| T
    V -->|"pauseAllFlows on lockdown"| R
```

### Flow Lifecycle
1. **Split**: Incoming `Transfer(to = owner)` routes to `FlowVault.executeSplit(...)`. Pulls bucket percentages (`bps` summing to `10000`, max 5 buckets) strictly from the incoming `amount` (never the whole wallet balance), assigning any rounding remainder to the last bucket. Skips cleanly (`SplitSkipped`) if paused, low balance, or low allowance.
2. **Goal**: Any bucket with `target > 0` shares the exact same `executeSplit` code path. Tracks cumulative `saved[flowId][bucketId]`, caps contributions at `target - saved`, emits `GoalProgress` / `GoalReached`, and redirects overshoot or post-goal shares to `flow.overflowRecipient`.
3. **Guard**: Outgoing `Transfer(from = owner)` where `amount >= guardThreshold` or `recipient` is on `blocklist` (and not a flow bucket, overflow recipient, or safe address) triggers `FlowVault.lockdown(...)`, pausing every flow for that owner across all tokens and sweeping `min(balance, allowance, protectedCap)` to `safeAddress`.

---

## 3. Why Reactive Omni

ChainFlow is built strictly on the **Reactive Omni** model (`reactive-lib-omni v0.1.0`):
- **Dynamic per-user subscriptions without dual-VM workarounds**: Because Omni contracts execute directly on Reactive Lasna EVM (eliminating legacy ReactVM separation), `ChainFlowReactive` statically subscribes to `FlowRegistry` events in its constructor and **dynamically calls `SYSTEM.subscribe` / `SYSTEM.unsubscribe` inside `react()`** whenever users create or delete flows. Split/Goal flows filter on `topic2 = owner` (incoming only) and Guard flows filter on `topic1 = owner` (outgoing only), avoiding global `Transfer` noise.
- **~1-second CometBFT finality for Guard**: On legacy ~12s+ chains or polling bots, an attacker can empty multiple approvals before an off-chain monitor reacts. Omni's ~1s CometBFT block times and instant finality minimize the reaction window between the first malicious outgoing transfer and `FlowVault.lockdown` sweeping remaining reachable funds.

---

## 4. Security Notes

- **Authentication**:
  - `ChainFlowReactive.react(LogRecord)` enforces `onlySystem` (`msg.sender == 0x8888888888888888888888888888888888888888`).
  - `FlowVault.executeSplit` and `FlowVault.lockdown` inherit `AbstractCallback` and enforce both `onlyServiceProvider` (`msg.sender == Base Sepolia Callback Proxy 0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6`) and `onlyCallbackSender(rvmSender)` (verifying the injected first argument equals `ChainFlowReactive`).
  - Only the flow owner can call `resumeFlow`; `FlowVault` can only pause flows via `pauseAllFlows`.
- **Safe-Address Timelock**: Changing a Guard flow's `safeAddress` requires `requestSafeAddressChange` followed by a **5-minute timelock (`SAFE_ADDRESS_DELAY`)** before `executeSafeAddressChange` succeeds—preventing a compromised key from immediately redirecting lockdown sweeps.
- **Replay Protection & Idempotency**:
  - `ChainFlowReactive` deduplicates incoming logs via `processedLogs[chainId][txHash][logIndex]`.
  - `FlowVault` enforces idempotency via `processed[block.chainid][txHash][logIndex][flowId]`.
- **Non-Custodial & Reentrancy Safe**: `FlowVault` never custodies funds, checks balance/allowance before mutating `saved`, follows Checks-Effects-Interactions, and guards callbacks with OpenZeppelin `ReentrancyGuard` + `SafeERC20`.
- **Loop Prevention**: `ChainFlowReactive` ignores transfers whose recipient is one of a flow's buckets, `overflowRecipient`, or `safeAddress`, ensuring `FlowVault`'s own payouts never retrigger Guard or downstream flows.
- **Guard's Limits**: Guard protects only the **remaining** funds `FlowVault` can reach (`min(balance, allowance, protectedCap)`). It **cannot reverse or claw back the first malicious transfer** that already settled on Base Sepolia before the callback lands.

---

## 5. Deployed Addresses

Populated automatically into [`deployments.json`](./deployments.json) when you run `.\contracts\script\deploy-all.ps1`:

| Contract | Network | Chain ID | Address |
| :--- | :--- | :--- | :--- |
| `FlowRegistry` | Base Sepolia | `84532` | *See `deployments.json` after deploy* |
| `FlowVault` | Base Sepolia | `84532` | *See `deployments.json` after deploy* |
| `ChainFlowToken` (Mock `cfUSD`) | Base Sepolia | `84532` | *See `deployments.json` after deploy* |
| `ChainFlowReactive` | Reactive Lasna | `5318007` | *See `deployments.json` after deploy* |
| Omni System Contract | Reactive Lasna | `5318007` | `0x8888888888888888888888888888888888888888` |
| Base Sepolia Callback Proxy | Base Sepolia | `84532` | `0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6` |

---

## 6. Testnet Evidence Table

Generated automatically into [`evidence.md`](./evidence.md) by `.\contracts\script\run-demo.ps1` (in order: Origin Tx → Reactive Tx → Callback Tx):

| Step | Origin Tx (Base Sepolia) | Reactive Tx (Lasna) | Callback Tx (Base Sepolia) |
| :--- | :--- | :--- | :--- |
| Income #1 (Split + Goal Progress) | *Populated in `evidence.md`* | *Populated in `evidence.md`* | *Populated in `evidence.md`* |
| Income #2 (Split + Goal Reached + Overflow) | *Populated in `evidence.md`* | *Populated in `evidence.md`* | *Populated in `evidence.md`* |
| Drain Attempt → Guard Lockdown | *Populated in `evidence.md`* | *Populated in `evidence.md`* | *Populated in `evidence.md`* |

---

## 7. Developer Setup Steps

### Prerequisites
- [Foundry](https://getfoundry.sh/) (`forge`, `cast`)
- Node.js 20+ (`npm`)
- A testnet wallet funded with Base Sepolia ETH and Reactive Lasna `lREACT`

### 1. Build & Test Contracts Locally (31 Forge Tests via `OmniSim`)
```powershell
cd contracts
forge build
forge test -vv
```

### 2. Deploy All Contracts + Mock USDC (`deployments.json`)
```powershell
Copy-Item .env.example .env
# Edit contracts/.env with your PRIVATE_KEY and RPC URLs
.\script\deploy-all.ps1
```
This deploys `FlowRegistry` + `ChainFlowToken` (`cfUSD`) on Base Sepolia, `ChainFlowReactive` on Lasna, `FlowVault` on Base Sepolia, binds both contracts, and writes root `deployments.json`.

### 3. Run the Live Testnet End-to-End Demo (`evidence.md`)
```powershell
.\script\run-demo.ps1
```
Approves `FlowVault`, creates Split/Goal/Guard flows, triggers two income events (Split + Goal fill + Overflow) and one drain event (Guard Lockdown), and records Origin → Reactive → Callback tx hashes in `evidence.md`.

### 4. Launch the Next.js Frontend (No Backend)
```powershell
cd ..\frontend
Copy-Item .env.example .env.local
# Paste addresses from deployments.json into frontend/.env.local (or enter them in the UI "Contracts" drawer)
npm install
npm run dev
```
Open `http://localhost:3000`.

---

## 8. Demo Video Script (< 3 Minutes, Ending on Lockdown)

- **`0:00 – 0:25` · Problem & Wallet Connect (`/`)**  
  Show the ChainFlow landing page and connect MetaMask on Base Sepolia (`84532`). Explain: *"Normally, splitting paychecks or protecting a hot wallet requires either locking funds in a custodial vault or running centralized bots. ChainFlow keeps every token in your wallet and uses Reactive Omni as an autonomous brain."*
- **`0:25 – 0:55` · Guided Approval & Templates (`/create`)**  
  Click **Approve FlowVault for cfUSD**. Switch through the **Split**, **Goal**, and **Guard** template tabs: create a Split (`30%` Savings / `70%` Retained), a Goal (`50%` toward `300 cfUSD` target with an overflow wallet), and a Guard (`400 cfUSD` outgoing threshold, Safe Address, `1,000 cfUSD` protected cap).
- **`0:55 – 1:35` · Income, Split & Goal Fill (`/demo` → `/dashboard`)**  
  Open the **Demo Panel**, click **Mint 1,000 cfUSD Faucet**, then **Simulate Income** (`400 cfUSD`) twice. Jump to **Dashboard** to show the live flows reconstructed from `FlowRegistry` events and the Goal progress bar filling from `200 / 300` to `300 / 300 (Goal Reached)` with excess redirected to the overflow recipient.
- **`1:35 – 2:10` · Cross-Chain Execution History (`/history`)**  
  Open **Execution History** and point to the correlated 3-hop trace for each split: Base Sepolia **Origin Tx**, Reactive Lasna **Reactive Tx** (`lasna.reactscan.net`), and Base Sepolia **Callback Tx** (`sepolia.basescan.org`) with measured block-to-block latency.
- **`2:10 – 2:45` · The Drain & Guard Lockdown Finale (`/demo` → `/dashboard` → `/history`)**  
  Return to **Demo Panel**, set **Simulate Drain** to `450 cfUSD` (above the `400 cfUSD` threshold) to `0x...dEaD`, and click **Simulate Drain**. Narrate: *"Guard can't reverse that first outgoing transfer—but watch Reactive Lasna's ~1-second finality kick in."* Refresh **Execution History** and **Dashboard**: `LockdownTriggered` fires, **all flows flip to Paused**, and the remaining reachable `cfUSD` sweeps automatically to the Safe Address. End on the `LockdownTriggered` trace!
