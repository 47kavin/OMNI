"use client";

import { useEffect, useState } from "react";
import { useAccount, useChainId, usePublicClient, useSwitchChain, useWaitForTransactionReceipt, useWriteContract } from "wagmi";
import { formatUnits, isAddress, type Address } from "viem";
import { Pause, Play, RefreshCw, Shield, Split, Target, Trash2 } from "lucide-react";
import { FLOW_REGISTRY_ABI, baseSepolia } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";
import { fetchUserFlowsFromEvents, type UserFlow } from "@/lib/chainData";
import { shortAddr } from "@/components/AppShell";

const FLOW_TYPE_META = [
  { label: "Split", badge: "bg-cyan-500/15 text-cyan-300", icon: Split },
  { label: "Goal", badge: "bg-violet-500/15 text-violet-300", icon: Target },
  { label: "Guard", badge: "bg-amber-500/15 text-amber-300", icon: Shield },
] as const;

export default function DashboardPage() {
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { switchChain } = useSwitchChain();
  const baseClient = usePublicClient({ chainId: baseSepolia.id });
  const { validRegistry, validVault } = useContractAddresses();

  const [flows, setFlows] = useState<UserFlow[]>([]);
  const [loading, setLoading] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [newSafeMap, setNewSafeMap] = useState<Record<string, string>>({});

  const { writeContractAsync, data: txHash, isPending } = useWriteContract();
  const { isLoading: isConfirming, isSuccess: isConfirmed } = useWaitForTransactionReceipt({
    hash: txHash,
    chainId: baseSepolia.id,
  });

  const loadFlows = async () => {
    if (!baseClient || !validRegistry || !address) return;
    setLoading(true);
    try {
      const list = await fetchUserFlowsFromEvents(baseClient, validRegistry, validVault, address);
      setFlows(list);
    } catch (err) {
      setStatusMsg(`Failed to read chain events: ${err instanceof Error ? err.message.slice(0, 120) : String(err)}`);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    void loadFlows();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [baseClient, validRegistry, validVault, address]);

  useEffect(() => {
    if (isConfirmed) {
      void loadFlows();
      setStatusMsg("Flow action confirmed on Base Sepolia.");
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [isConfirmed]);

  const runAction = async (label: string, fn: () => Promise<`0x${string}`>) => {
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
          <h1 className="text-2xl font-semibold text-white">Flows Dashboard</h1>
          <p className="mt-1 text-sm text-slate-400">
            Reconstructed directly from <code>FlowCreated</code>, <code>FlowUpdated</code>, <code>FlowDeleted</code>,
            and <code>GoalProgress</code> chain events.
          </p>
        </div>
        <button
          onClick={() => void loadFlows()}
          disabled={loading}
          className="inline-flex items-center gap-1.5 rounded-xl border border-slate-700 bg-slate-900 px-3.5 py-2 text-xs font-medium text-slate-200 hover:bg-slate-800"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${loading ? "animate-spin" : ""}`} />
          Refresh Events
        </button>
      </div>

      {statusMsg && (
        <div className="rounded-xl border border-cyan-500/30 bg-cyan-500/10 px-4 py-2.5 text-xs text-cyan-200">
          {statusMsg}
        </div>
      )}

      {!isConnected || !validRegistry ? (
        <div className="rounded-2xl border border-dashed border-slate-800 p-10 text-center text-sm text-slate-400">
          Connect your wallet and set <code>FlowRegistry</code> in Contracts to load your flows.
        </div>
      ) : flows.length === 0 ? (
        <div className="rounded-2xl border border-dashed border-slate-800 p-10 text-center text-sm text-slate-400">
          {loading ? "Scanning Base Sepolia logs…" : "No flows found for this wallet yet."}
        </div>
      ) : (
        <div className="grid gap-5">
          {flows.map((f) => {
            const meta = FLOW_TYPE_META[f.flowType];
            const Icon = meta.icon;
            const idKey = f.flowId.toString();

            return (
              <article
                key={idKey}
                className="rounded-2xl border border-slate-800 bg-slate-900/70 p-5"
              >
                <div className="flex flex-wrap items-center justify-between gap-3">
                  <div className="flex flex-wrap items-center gap-2.5">
                    <span className={`inline-flex items-center gap-1.5 rounded-lg px-2.5 py-1 text-xs font-semibold ${meta.badge}`}>
                      <Icon className="h-3.5 w-3.5" />
                      {meta.label} #{idKey}
                    </span>
                    <span className="font-mono text-xs text-slate-400">Token: {shortAddr(f.token)}</span>
                    {f.deleted ? (
                      <span className="rounded-full bg-slate-800 px-2.5 py-0.5 text-xs text-slate-400">Deleted</span>
                    ) : f.paused ? (
                      <span className="rounded-full bg-rose-500/15 px-2.5 py-0.5 text-xs font-medium text-rose-300">
                        Paused
                      </span>
                    ) : (
                      <span className="rounded-full bg-emerald-500/15 px-2.5 py-0.5 text-xs font-medium text-emerald-300">
                        Active
                      </span>
                    )}
                  </div>

                  {!f.deleted && (
                    <div className="flex items-center gap-2">
                      <button
                        disabled={busy}
                        onClick={() =>
                          void runAction(f.paused ? "Resume Flow" : "Pause Flow", () =>
                            writeContractAsync({
                              address: validRegistry,
                              abi: FLOW_REGISTRY_ABI,
                              functionName: f.paused ? "resumeFlow" : "pauseFlow",
                              args: [f.flowId],
                            })
                          )
                        }
                        className="inline-flex items-center gap-1 rounded-lg border border-slate-700 bg-slate-800 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-700 disabled:opacity-40"
                      >
                        {f.paused ? <Play className="h-3 w-3" /> : <Pause className="h-3 w-3" />}
                        {f.paused ? "Resume" : "Pause"}
                      </button>
                      <button
                        disabled={busy}
                        onClick={() =>
                          void runAction("Delete Flow", () =>
                            writeContractAsync({
                              address: validRegistry,
                              abi: FLOW_REGISTRY_ABI,
                              functionName: "deleteFlow",
                              args: [f.flowId],
                            })
                          )
                        }
                        className="inline-flex items-center gap-1 rounded-lg border border-rose-500/30 bg-rose-500/10 px-3 py-1.5 text-xs font-medium text-rose-300 hover:bg-rose-500/20 disabled:opacity-40"
                      >
                        <Trash2 className="h-3 w-3" />
                        Delete
                      </button>
                    </div>
                  )}
                </div>

                {/* Buckets & Goal Progress Bars */}
                {f.buckets.length > 0 && (
                  <div className="mt-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                    {f.buckets.map((b, idx) => {
                      const isGoal = b.target > 0n;
                      const pct =
                        isGoal && b.target > 0n
                          ? Math.min(100, Number((b.saved * 10000n) / b.target) / 100)
                          : 0;
                      return (
                        <div key={idx} className="rounded-xl border border-slate-800 bg-slate-950/70 p-3 text-xs">
                          <div className="flex items-center justify-between">
                            <span className="font-mono text-slate-200">
                              {b.recipient.toLowerCase() === address?.toLowerCase()
                                ? "Self (Retained)"
                                : shortAddr(b.recipient)}
                            </span>
                            <span className="font-semibold text-cyan-300">{(b.bps / 100).toFixed(2)}%</span>
                          </div>
                          {isGoal && (
                            <div className="mt-2.5">
                              <div className="flex justify-between text-[11px] text-slate-400">
                                <span>{b.reached ? "Goal Reached" : "Goal Progress"}</span>
                                <span className="font-mono text-slate-200">
                                  {formatUnits(b.saved, 6)} / {formatUnits(b.target, 6)}
                                </span>
                              </div>
                              <div className="mt-1 h-2 overflow-hidden rounded-full bg-slate-800">
                                <div
                                  style={{ width: `${pct}%` }}
                                  className={`h-full transition-all ${
                                    b.reached ? "bg-emerald-400" : "bg-violet-400"
                                  }`}
                                />
                              </div>
                            </div>
                          )}
                        </div>
                      );
                    })}
                  </div>
                )}

                {/* Guard / Overflow Metadata */}
                <div className="mt-4 flex flex-wrap gap-4 text-xs text-slate-400">
                  {f.flowType === 1 && (
                    <span>
                      Overflow:{" "}
                      <code className="text-slate-200">
                        {f.overflowRecipient === "0x0000000000000000000000000000000000000000"
                          ? "Owner Wallet"
                          : shortAddr(f.overflowRecipient)}
                      </code>
                    </span>
                  )}
                  {f.flowType === 2 && (
                    <>
                      <span>
                        Safe Address: <code className="text-amber-300">{shortAddr(f.safeAddress)}</code>
                      </span>
                      <span>
                        Threshold: <code className="text-slate-200">{formatUnits(f.guardThreshold, 6)}</code>
                      </span>
                    </>
                  )}
                  {f.blocklist.length > 0 && (
                    <span>Blocklist: {f.blocklist.map((a) => shortAddr(a)).join(", ")}</span>
                  )}
                </div>

                {/* Safe Address 5-minute Timelock Controls for Guard Flows */}
                {f.flowType === 2 && !f.deleted && (
                  <div className="mt-4 flex flex-wrap items-center gap-2 border-t border-slate-800 pt-3">
                    <input
                      value={newSafeMap[idKey] ?? ""}
                      onChange={(e) => setNewSafeMap((prev) => ({ ...prev, [idKey]: e.target.value }))}
                      placeholder="New Safe 0x... (5-min timelock)"
                      className="min-w-[220px] flex-1 rounded-lg border border-slate-700 bg-slate-950 px-3 py-1.5 font-mono text-xs text-white focus:border-amber-500 focus:outline-none"
                    />
                    <button
                      disabled={busy || !isAddress(newSafeMap[idKey] ?? "")}
                      onClick={() =>
                        void runAction("Request Safe Change", () =>
                          writeContractAsync({
                            address: validRegistry,
                            abi: FLOW_REGISTRY_ABI,
                            functionName: "requestSafeAddressChange",
                            args: [f.flowId, newSafeMap[idKey] as Address],
                          })
                        )
                      }
                      className="rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-1.5 text-xs font-medium text-amber-300 hover:bg-amber-500/20 disabled:opacity-40"
                    >
                      Queue Safe Change
                    </button>
                    <button
                      disabled={busy}
                      onClick={() =>
                        void runAction("Execute Safe Change", () =>
                          writeContractAsync({
                            address: validRegistry,
                            abi: FLOW_REGISTRY_ABI,
                            functionName: "executeSafeAddressChange",
                            args: [f.flowId],
                          })
                        )
                      }
                      className="rounded-lg border border-slate-700 bg-slate-800 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-700 disabled:opacity-40"
                    >
                      Execute After 5m
                    </button>
                  </div>
                )}
              </article>
            );
          })}
        </div>
      )}
    </div>
  );
}
