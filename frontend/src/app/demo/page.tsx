"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { useAccount, useChainId, useReadContract, useSwitchChain, useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { formatUnits, isAddress, parseUnits, type Address } from "viem";
import { ArrowRight, Coins, Flame, Sparkles } from "lucide-react";
import { ERC20_FAUCET_ABI, baseSepolia } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";

const DEFAULT_DRAIN_TARGET = "0x000000000000000000000000000000000000dEaD";

export default function DemoPage() {
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();
  const { validToken, validVault } = useContractAddresses();

  const [incomeAmount, setIncomeAmount] = useState("250");
  const [drainAmount, setDrainAmount] = useState("600");
  const [drainTarget, setDrainTarget] = useState(DEFAULT_DRAIN_TARGET);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);

  const { data: decimalsData } = useReadContract({
    address: validToken,
    abi: ERC20_FAUCET_ABI,
    functionName: "decimals",
    chainId: baseSepolia.id,
    query: { enabled: Boolean(validToken) },
  });
  const { data: symbolData } = useReadContract({
    address: validToken,
    abi: ERC20_FAUCET_ABI,
    functionName: "symbol",
    chainId: baseSepolia.id,
    query: { enabled: Boolean(validToken) },
  });
  const { data: balance, refetch: refetchBalance } = useReadContract({
    address: validToken,
    abi: ERC20_FAUCET_ABI,
    functionName: "balanceOf",
    args: address ? [address] : undefined,
    chainId: baseSepolia.id,
    query: { enabled: Boolean(validToken && address) },
  });
  const { data: allowance, refetch: refetchAllowance } = useReadContract({
    address: validToken,
    abi: ERC20_FAUCET_ABI,
    functionName: "allowance",
    args: address && validVault ? [address, validVault] : undefined,
    chainId: baseSepolia.id,
    query: { enabled: Boolean(validToken && address && validVault) },
  });

  const decimals = decimalsData ?? 6;
  const symbol = symbolData ?? "cfUSD";

  const { writeContractAsync, data: txHash, isPending } = useWriteContract();
  const { isLoading: isConfirming, isSuccess: isConfirmed } = useWaitForTransactionReceipt({
    hash: txHash,
    chainId: baseSepolia.id,
  });

  useEffect(() => {
    if (isConfirmed) {
      void refetchBalance();
      void refetchAllowance();
      setStatusMsg("Transaction confirmed on Base Sepolia. Check Execution History in a few seconds for the Reactive callback.");
    }
  }, [isConfirmed, refetchBalance, refetchAllowance]);

  const runTx = async (label: string, fn: () => Promise<`0x${string}`>) => {
    if (chainId !== baseSepolia.id) {
      switchChain({ chainId: baseSepolia.id });
      return;
    }
    try {
      setStatusMsg(`Submitting ${label}…`);
      await fn();
    } catch (err) {
      setStatusMsg(`${label} failed: ${err instanceof Error ? err.message.slice(0, 140) : String(err)}`);
    }
  };

  const busy = isPending || isConfirming;

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-semibold text-white">Demo Panel</h1>
          <p className="mt-1 text-sm text-slate-400">
            Mint mock USDC (<code>cfUSD</code>) on Base Sepolia, simulate incoming income (Split/Goal), or simulate an
            unauthorized drain (Guard Lockdown).
          </p>
        </div>
        <Link
          href="/history"
          className="inline-flex items-center gap-1.5 rounded-xl border border-slate-700 bg-slate-900 px-3.5 py-2 text-xs font-medium text-cyan-300 hover:bg-slate-800"
        >
          View Execution History <ArrowRight className="h-3.5 w-3.5" />
        </Link>
      </div>

      {statusMsg && (
        <div className="rounded-xl border border-cyan-500/30 bg-cyan-500/10 px-4 py-2.5 text-xs text-cyan-200">
          {statusMsg}
        </div>
      )}

      {/* Balance & Mock USDC Faucet */}
      <section className="flex flex-wrap items-center justify-between gap-4 rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
        <div>
          <div className="flex items-center gap-2 text-xs text-slate-400">
            <Coins className="h-4 w-4 text-cyan-400" />
            Wallet Balance ({symbol})
          </div>
          <div className="mt-1 text-2xl font-semibold text-white">
            {balance !== undefined ? `${formatUnits(balance, decimals)} ${symbol}` : "—"}
          </div>
          <div className="mt-1 text-xs text-slate-400">
            Vault Allowance:{" "}
            <span className="font-mono text-slate-200">
              {allowance === undefined
                ? "—"
                : allowance > 10n ** 30n
                  ? "Unlimited"
                  : `${formatUnits(allowance, decimals)} ${symbol}`}
            </span>
          </div>
        </div>

        <button
          disabled={busy || !isConnected || !validToken || !address}
          onClick={() =>
            void runTx("Mock USDC Faucet (1,000)", () =>
              writeContractAsync({
                address: validToken!,
                abi: ERC20_FAUCET_ABI,
                functionName: "faucet",
                args: [address!, parseUnits("1000", decimals)],
              })
            )
          }
          className="inline-flex items-center gap-2 rounded-xl bg-emerald-500 px-4 py-2.5 text-xs font-semibold text-slate-950 hover:bg-emerald-400 disabled:opacity-40"
        >
          <Coins className="h-4 w-4" />
          Mint 1,000 {symbol} Faucet
        </button>
      </section>

      <div className="grid gap-6 md:grid-cols-2">
        {/* Simulate Income */}
        <section className="flex flex-col justify-between rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
          <div>
            <div className="flex items-center gap-2">
              <div className="rounded-lg bg-cyan-500/15 p-2 text-cyan-400">
                <Sparkles className="h-4 w-4" />
              </div>
              <div>
                <h2 className="text-base font-semibold text-white">Simulate Income</h2>
                <p className="text-xs text-slate-400">
                  Mints incoming <code>{symbol}</code> directly to your wallet to trigger Split &amp; Goal flows.
                </p>
              </div>
            </div>

            <label className="mt-4 block text-xs text-slate-300">
              Incoming Amount ({symbol})
              <input
                type="number"
                min="1"
                value={incomeAmount}
                onChange={(e) => setIncomeAmount(e.target.value)}
                className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white focus:border-cyan-500 focus:outline-none"
              />
            </label>
          </div>

          <button
            disabled={busy || !isConnected || !validToken || !address}
            onClick={() =>
              void runTx("Simulate Income", () =>
                writeContractAsync({
                  address: validToken!,
                  abi: ERC20_FAUCET_ABI,
                  functionName: "faucet",
                  args: [address!, parseUnits(incomeAmount || "0", decimals)],
                })
              )
            }
            className="mt-5 rounded-xl bg-cyan-500 px-4 py-2.5 text-xs font-semibold text-slate-950 hover:bg-cyan-400 disabled:opacity-40"
          >
            Simulate Income ({incomeAmount || "0"} {symbol})
          </button>
        </section>

        {/* Simulate Drain */}
        <section className="flex flex-col justify-between rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
          <div>
            <div className="flex items-center gap-2">
              <div className="rounded-lg bg-rose-500/15 p-2 text-rose-400">
                <Flame className="h-4 w-4" />
              </div>
              <div>
                <h2 className="text-base font-semibold text-white">Simulate Drain</h2>
                <p className="text-xs text-slate-400">
                  Sends an outgoing transfer to trigger Guard lockdown, pause all flows, and sweep remaining funds to
                  Safe.
                </p>
              </div>
            </div>

            <div className="mt-4 space-y-3">
              <label className="block text-xs text-slate-300">
                Outgoing Recipient (non-whitelisted / attacker)
                <input
                  value={drainTarget}
                  onChange={(e) => setDrainTarget(e.target.value)}
                  placeholder="0x..."
                  className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-white focus:border-rose-500 focus:outline-none"
                />
              </label>
              <label className="block text-xs text-slate-300">
                Drain Amount ({symbol})
                <input
                  type="number"
                  min="1"
                  value={drainAmount}
                  onChange={(e) => setDrainAmount(e.target.value)}
                  className="mt-1 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white focus:border-rose-500 focus:outline-none"
                />
              </label>
            </div>
          </div>

          <button
            disabled={busy || !isConnected || !validToken || !isAddress(drainTarget.trim())}
            onClick={() =>
              void runTx("Simulate Drain", () =>
                writeContractAsync({
                  address: validToken!,
                  abi: ERC20_FAUCET_ABI,
                  functionName: "transfer",
                  args: [drainTarget.trim() as Address, parseUnits(drainAmount || "0", decimals)],
                })
              )
            }
            className="mt-5 rounded-xl bg-rose-500 px-4 py-2.5 text-xs font-semibold text-white hover:bg-rose-400 disabled:opacity-40"
          >
            Simulate Drain ({drainAmount || "0"} {symbol})
          </button>
        </section>
      </div>
    </div>
  );
}
