"use client";

import { useEffect, useMemo, useState } from "react";
import { useAccount, useChainId, useReadContract, useSwitchChain, useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { formatUnits, isAddress, maxUint256, parseUnits, zeroAddress, type Address } from "viem";
import { CheckCircle2, Plus, Shield, Split, Target, Trash2 } from "lucide-react";
import { ERC20_FAUCET_ABI, FLOW_REGISTRY_ABI, baseSepolia } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";

type TemplateMode = 0 | 1 | 2; // 0 = Split, 1 = Goal, 2 = Guard

type BucketDraft = {
  recipient: string;
  percent: string;
  target: string;
};

export default function CreateFlowPage() {
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();
  const { validRegistry, validVault, validToken, addresses } = useContractAddresses();

  const [mode, setMode] = useState<TemplateMode>(0);
  const [tokenInput, setTokenInput] = useState(addresses.token);
  const [buckets, setBuckets] = useState<BucketDraft[]>([
    { recipient: "", percent: "30", target: "0" },
    { recipient: "", percent: "70", target: "0" },
  ]);
  const [overflowRecipient, setOverflowRecipient] = useState("");
  const [safeAddress, setSafeAddress] = useState("");
  const [guardThreshold, setGuardThreshold] = useState("500");
  const [protectedCap, setProtectedCap] = useState("10000");
  const [blocklistText, setBlocklistText] = useState("");
  const [statusMsg, setStatusMsg] = useState<string | null>(null);

  useEffect(() => {
    if (!tokenInput && addresses.token) setTokenInput(addresses.token);
  }, [addresses.token, tokenInput]);

  const tokenAddr = isAddress(tokenInput.trim()) ? (tokenInput.trim() as Address) : validToken;

  const { data: decimalsData } = useReadContract({
    address: tokenAddr,
    abi: ERC20_FAUCET_ABI,
    functionName: "decimals",
    chainId: baseSepolia.id,
    query: { enabled: Boolean(tokenAddr) },
  });
  const { data: symbolData } = useReadContract({
    address: tokenAddr,
    abi: ERC20_FAUCET_ABI,
    functionName: "symbol",
    chainId: baseSepolia.id,
    query: { enabled: Boolean(tokenAddr) },
  });
  const { data: allowance, refetch: refetchAllowance } = useReadContract({
    address: tokenAddr,
    abi: ERC20_FAUCET_ABI,
    functionName: "allowance",
    args: address && validVault ? [address, validVault] : undefined,
    chainId: baseSepolia.id,
    query: { enabled: Boolean(tokenAddr && address && validVault) },
  });

  const decimals = decimalsData ?? 6;
  const symbol = symbolData ?? "TOKEN";
  const hasApproval = allowance !== undefined && allowance > 0n;

  const { writeContractAsync, data: txHash, isPending } = useWriteContract();
  const { isLoading: isConfirming, isSuccess: isConfirmed } = useWaitForTransactionReceipt({
    hash: txHash,
    chainId: baseSepolia.id,
  });

  useEffect(() => {
    if (isConfirmed) {
      void refetchAllowance();
      setStatusMsg("Transaction confirmed on Base Sepolia.");
    }
  }, [isConfirmed, refetchAllowance]);

  const selectTemplate = (next: TemplateMode) => {
    setMode(next);
    if (next === 0) {
      setBuckets([
        { recipient: "", percent: "30", target: "0" },
        { recipient: address ?? "", percent: "70", target: "0" },
      ]);
    } else if (next === 1) {
      setBuckets([
        { recipient: "", percent: "40", target: "500" },
        { recipient: address ?? "", percent: "60", target: "0" },
      ]);
    } else {
      setBuckets([]);
    }
  };

  const totalBps = useMemo(
    () =>
      buckets.reduce((sum, b) => {
        const val = Number(b.percent);
        return sum + (Number.isFinite(val) && val > 0 ? Math.round(val * 100) : 0);
      }, 0),
    [buckets]
  );

  const busy = isPending || isConfirming;

  const submitApprove = async () => {
    if (!tokenAddr || !validVault) return;
    if (chainId !== baseSepolia.id) {
      switchChain({ chainId: baseSepolia.id });
      return;
    }
    try {
      setStatusMsg("Submitting ERC-20 approve for FlowVault…");
      await writeContractAsync({
        address: tokenAddr,
        abi: ERC20_FAUCET_ABI,
        functionName: "approve",
        args: [validVault, maxUint256],
      });
    } catch (err) {
      setStatusMsg(`Approve failed: ${err instanceof Error ? err.message.slice(0, 120) : String(err)}`);
    }
  };

  const submitCreateFlow = async () => {
    if (!validRegistry || !tokenAddr) {
      setStatusMsg("Configure FlowRegistry and token address first.");
      return;
    }
    if (chainId !== baseSepolia.id) {
      switchChain({ chainId: baseSepolia.id });
      return;
    }

    const blocklist = blocklistText
      .split(/[\s,]+/)
      .map((s) => s.trim())
      .filter(Boolean);
    if (blocklist.some((a) => !isAddress(a))) {
      setStatusMsg("Blocklist contains an invalid address.");
      return;
    }

    let formattedBuckets: { recipient: Address; bps: number; target: bigint }[] = [];
    if (mode !== 2) {
      if (buckets.length === 0 || buckets.length > 5) {
        setStatusMsg("Split/Goal flows require 1 to 5 buckets.");
        return;
      }
      if (totalBps !== 10_000) {
        setStatusMsg(`Bucket percentages must sum to 100% (currently ${(totalBps / 100).toFixed(2)}%).`);
        return;
      }
      for (const b of buckets) {
        if (!isAddress(b.recipient.trim())) {
          setStatusMsg("Every bucket must have a valid 0x recipient address.");
          return;
        }
      }
      formattedBuckets = buckets.map((b) => ({
        recipient: b.recipient.trim() as Address,
        bps: Math.round(Number(b.percent) * 100),
        target: mode === 1 && Number(b.target) > 0 ? parseUnits(b.target, decimals) : 0n,
      }));
      if (mode === 1 && !formattedBuckets.some((b) => b.target > 0n)) {
        setStatusMsg("Goal flow requires at least one bucket with target > 0.");
        return;
      }
    }

    const safe = mode === 2 ? safeAddress.trim() : zeroAddress;
    if (mode === 2 && !isAddress(safe)) {
      setStatusMsg("Guard flow requires a valid Safe Address.");
      return;
    }

    const overflow =
      mode === 1 && overflowRecipient.trim() ? overflowRecipient.trim() : zeroAddress;
    if (mode === 1 && overflow !== zeroAddress && !isAddress(overflow)) {
      setStatusMsg("Overflow recipient must be a valid address (or left blank to retain).");
      return;
    }

    const thresholdWei = mode === 2 ? parseUnits(guardThreshold || "0", decimals) : 0n;
    const capWei = mode === 2 ? parseUnits(protectedCap || "0", decimals) : 0n;
    if (mode === 2 && (thresholdWei <= 0n || capWei <= 0n)) {
      setStatusMsg("Guard requires positive threshold and protected cap.");
      return;
    }

    try {
      setStatusMsg("Creating flow in FlowRegistry…");
      await writeContractAsync({
        address: validRegistry,
        abi: FLOW_REGISTRY_ABI,
        functionName: "createFlow",
        args: [
          mode,
          tokenAddr,
          safe as Address,
          overflow as Address,
          formattedBuckets,
          thresholdWei,
          capWei,
          blocklist as Address[],
        ],
      });
    } catch (err) {
      setStatusMsg(`Create failed: ${err instanceof Error ? err.message.slice(0, 140) : String(err)}`);
    }
  };

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold text-white">Create Autopilot Flow</h1>
        <p className="mt-1 text-sm text-slate-400">
          Step 1: Approve <code>FlowVault</code> to pull your ERC-20 token. Step 2: Choose Split, Goal, or Guard and
          publish to <code>FlowRegistry</code>.
        </p>
      </div>

      {statusMsg && (
        <div className="rounded-xl border border-cyan-500/30 bg-cyan-500/10 px-4 py-2.5 text-xs text-cyan-200">
          {statusMsg}
        </div>
      )}

      {/* Guided Step 1: Token & ERC20 Approve */}
      <section className="rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
        <div className="flex flex-wrap items-center justify-between gap-4">
          <div className="min-w-[260px] flex-1">
            <div className="flex items-center gap-2 text-xs font-semibold uppercase tracking-wider text-cyan-400">
              <span>Step 1 · Guided Vault Approval</span>
              {hasApproval && (
                <span className="inline-flex items-center gap-1 rounded-full bg-emerald-500/15 px-2 py-0.5 text-[11px] normal-case text-emerald-300">
                  <CheckCircle2 className="h-3 w-3" /> Approved
                </span>
              )}
            </div>
            <label className="mt-2 block text-xs text-slate-300">
              ERC-20 Token Address (Base Sepolia)
              <input
                value={tokenInput}
                onChange={(e) => setTokenInput(e.target.value)}
                placeholder="0x..."
                className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
              />
            </label>
          </div>

          <div className="flex flex-col items-start gap-2 sm:items-end">
            <div className="text-xs text-slate-400">
              Current Vault Allowance:{" "}
              <span className="font-mono text-slate-200">
                {allowance === undefined
                  ? "—"
                  : allowance > 10n ** 30n
                    ? `Unlimited ${symbol}`
                    : `${formatUnits(allowance, decimals)} ${symbol}`}
              </span>
            </div>
            <button
              disabled={busy || !isConnected || !tokenAddr || !validVault}
              onClick={() => void submitApprove()}
              className="rounded-xl bg-cyan-500 px-4 py-2 text-xs font-semibold text-slate-950 hover:bg-cyan-400 disabled:opacity-40"
            >
              {hasApproval ? `Re-approve ${symbol}` : `Approve FlowVault for ${symbol}`}
            </button>
          </div>
        </div>
      </section>

      {/* Guided Step 2: Three Template Forms */}
      <section className="rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
        <div className="text-xs font-semibold uppercase tracking-wider text-cyan-400">Step 2 · Flow Template</div>

        <div className="mt-3 grid gap-3 sm:grid-cols-3">
          <TemplateTab
            active={mode === 0}
            icon={Split}
            title="Split Template"
            desc="Percentage buckets (sum = 100%, max 5) on incoming tokens."
            onClick={() => selectTemplate(0)}
          />
          <TemplateTab
            active={mode === 1}
            icon={Target}
            title="Goal Template"
            desc="Target savings buckets with automatic overflow redirection."
            onClick={() => selectTemplate(1)}
          />
          <TemplateTab
            active={mode === 2}
            icon={Shield}
            title="Guard Template"
            desc="Detect large/blocklisted outgoing transfers and sweep to Safe."
            onClick={() => selectTemplate(2)}
          />
        </div>

        <div className="mt-6 space-y-5">
          {mode !== 2 && (
            <div className="space-y-3">
              <div className="flex items-center justify-between">
                <span className="text-xs font-medium text-slate-300">
                  Buckets (max 5 · must sum to 100% · use your own address to retain a share)
                </span>
                <span
                  className={`text-xs font-semibold ${
                    totalBps === 10_000 ? "text-emerald-400" : "text-amber-400"
                  }`}
                >
                  Total: {(totalBps / 100).toFixed(2)}%
                </span>
              </div>

              {buckets.map((b, idx) => (
                <div key={idx} className="grid gap-2 sm:grid-cols-12">
                  <input
                    value={b.recipient}
                    onChange={(e) =>
                      setBuckets((prev) => prev.map((r, i) => (i === idx ? { ...r, recipient: e.target.value } : r)))
                    }
                    placeholder="Recipient 0x..."
                    className="rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none sm:col-span-6"
                  />
                  <div className="flex items-center gap-1.5 sm:col-span-2">
                    <input
                      type="number"
                      min="0.01"
                      max="100"
                      step="0.5"
                      value={b.percent}
                      onChange={(e) =>
                        setBuckets((prev) => prev.map((r, i) => (i === idx ? { ...r, percent: e.target.value } : r)))
                      }
                      className="w-full rounded-xl border border-slate-700 bg-slate-950 px-2.5 py-2 text-right text-xs text-white focus:border-cyan-500 focus:outline-none"
                    />
                    <span className="text-xs text-slate-400">%</span>
                  </div>
                  {mode === 1 ? (
                    <input
                      type="number"
                      min="0"
                      step="1"
                      value={b.target}
                      onChange={(e) =>
                        setBuckets((prev) => prev.map((r, i) => (i === idx ? { ...r, target: e.target.value } : r)))
                      }
                      placeholder={`Target (${symbol}, 0 = none)`}
                      className="rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white focus:border-cyan-500 focus:outline-none sm:col-span-3"
                    />
                  ) : (
                    <div className="hidden items-center text-xs text-slate-500 sm:col-span-3 sm:flex">
                      No target cap
                    </div>
                  )}
                  <div className="flex items-center justify-end sm:col-span-1">
                    {buckets.length > 1 && (
                      <button
                        onClick={() => setBuckets((prev) => prev.filter((_, i) => i !== idx))}
                        className="rounded-lg p-2 text-slate-400 hover:bg-slate-800 hover:text-rose-400"
                      >
                        <Trash2 className="h-4 w-4" />
                      </button>
                    )}
                  </div>
                </div>
              ))}

              {buckets.length < 5 && (
                <button
                  onClick={() => setBuckets((prev) => [...prev, { recipient: "", percent: "0", target: "0" }])}
                  className="inline-flex items-center gap-1 text-xs font-medium text-cyan-400 hover:text-cyan-300"
                >
                  <Plus className="h-3.5 w-3.5" /> Add Bucket
                </button>
              )}

              {mode === 1 && (
                <label className="block pt-2 text-xs text-slate-300">
                  Overflow Recipient (receives excess once a goal fills; leave blank to retain in your wallet)
                  <input
                    value={overflowRecipient}
                    onChange={(e) => setOverflowRecipient(e.target.value)}
                    placeholder="0x... (optional)"
                    className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
                  />
                </label>
              )}
            </div>
          )}

          {mode === 2 && (
            <div className="grid gap-4 sm:grid-cols-3">
              <label className="block text-xs text-slate-300 sm:col-span-3">
                Safe / Cold Wallet Address (5-minute timelock applies to later changes)
                <input
                  value={safeAddress}
                  onChange={(e) => setSafeAddress(e.target.value)}
                  placeholder="0x..."
                  className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-amber-500 focus:outline-none"
                />
              </label>
              <label className="block text-xs text-slate-300">
                Guard Threshold ({symbol})
                <input
                  type="number"
                  min="1"
                  value={guardThreshold}
                  onChange={(e) => setGuardThreshold(e.target.value)}
                  className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white focus:border-amber-500 focus:outline-none"
                />
              </label>
              <label className="block text-xs text-slate-300">
                Protected Sweep Cap ({symbol})
                <input
                  type="number"
                  min="1"
                  value={protectedCap}
                  onChange={(e) => setProtectedCap(e.target.value)}
                  className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white focus:border-amber-500 focus:outline-none"
                />
              </label>
            </div>
          )}

          <label className="block text-xs text-slate-300">
            {mode === 2
              ? "Blocklist Destinations (comma-separated; any transfer to these triggers Guard)"
              : "Ignored Sender Blocklist (comma-separated; optional)"}
            <input
              value={blocklistText}
              onChange={(e) => setBlocklistText(e.target.value)}
              placeholder="0x..., 0x..."
              className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
            />
          </label>

          <div className="flex items-center justify-end gap-3 pt-2">
            <button
              disabled={busy || !isConnected || !validRegistry || !tokenAddr}
              onClick={() => void submitCreateFlow()}
              className="rounded-xl bg-cyan-500 px-5 py-2.5 text-sm font-semibold text-slate-950 hover:bg-cyan-400 disabled:opacity-40"
            >
              {busy ? "Submitting…" : "Create Flow on Base Sepolia"}
            </button>
          </div>
        </div>
      </section>
    </div>
  );
}

function TemplateTab({
  active,
  icon: Icon,
  title,
  desc,
  onClick,
}: {
  active: boolean;
  icon: typeof Split;
  title: string;
  desc: string;
  onClick: () => void;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      className={`rounded-xl border p-4 text-left transition ${
        active
          ? "border-cyan-500/60 bg-cyan-500/10"
          : "border-slate-800 bg-slate-950/60 hover:border-slate-700"
      }`}
    >
      <div className="flex items-center gap-2">
        <Icon className={`h-4 w-4 ${active ? "text-cyan-300" : "text-slate-400"}`} />
        <span className="text-sm font-semibold text-white">{title}</span>
      </div>
      <p className="mt-1 text-xs text-slate-400">{desc}</p>
    </button>
  );
}
