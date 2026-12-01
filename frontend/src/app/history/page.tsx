"use client";

import { useEffect, useState } from "react";
import { useAccount, usePublicClient } from "wagmi";
import { formatUnits } from "viem";
import { ArrowRight, ArrowUpRight, Clock, RefreshCw } from "lucide-react";
import { baseSepolia, reactiveLasna } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";
import {
  fetchExecutionHistory,
  fetchUserFlowsFromEvents,
  type ExecutionTrace,
  type SkippedNotice,
} from "@/lib/chainData";
import { shortAddr } from "@/components/AppShell";

function formatLatency(sec?: number) {
  if (sec === undefined) return "—";
  return `${sec}s`;
}

export default function HistoryPage() {
  const { address, isConnected } = useAccount();
  const baseClient = usePublicClient({ chainId: baseSepolia.id });
  const reactiveClient = usePublicClient({ chainId: reactiveLasna.id });
  const { validRegistry, validVault, validReactive } = useContractAddresses();

  const [traces, setTraces] = useState<ExecutionTrace[]>([]);
  const [skipped, setSkipped] = useState<SkippedNotice[]>([]);
  const [loading, setLoading] = useState(false);

  const loadHistory = async () => {
    if (!baseClient || !address) return;
    setLoading(true);
    try {
      const flowIds = new Set<string>();
      if (validRegistry) {
        const flows = await fetchUserFlowsFromEvents(baseClient, validRegistry, validVault, address);
        for (const f of flows) flowIds.add(f.flowId.toString());
      }
      const res = await fetchExecutionHistory(
        baseClient,
        reactiveClient,
        validVault,
        validReactive,
        address,
        flowIds
      );
      setTraces(res.traces);
      setSkipped(res.skipped);
    } catch {
      // ignore transient RPC errors
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    void loadHistory();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [baseClient, reactiveClient, validRegistry, validVault, validReactive, address]);

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-semibold text-white">Execution History</h1>
          <p className="mt-1 text-sm text-slate-400">
            End-to-end trace from Base Sepolia origin tx → Reactive Lasna tx → Base Sepolia callback tx, with block
            timestamp latency.
          </p>
        </div>
        <button
          onClick={() => void loadHistory()}
          disabled={loading}
          className="inline-flex items-center gap-1.5 rounded-xl border border-slate-700 bg-slate-900 px-3.5 py-2 text-xs font-medium text-slate-200 hover:bg-slate-800"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${loading ? "animate-spin" : ""}`} />
          Refresh Trace
        </button>
      </div>

      {!isConnected || (!validVault && !validReactive) ? (
        <div className="rounded-2xl border border-dashed border-slate-800 p-10 text-center text-sm text-slate-400">
          Connect your wallet and set <code>FlowVault</code> / <code>ChainFlowReactive</code> in Contracts to inspect
          execution history.
        </div>
      ) : traces.length === 0 && skipped.length === 0 ? (
        <div className="rounded-2xl border border-dashed border-slate-800 p-10 text-center text-sm text-slate-400">
          {loading ? "Loading cross-chain logs…" : "No cross-chain executions recorded yet."}
        </div>
      ) : (
        <div className="space-y-4">
          {traces.map((t) => (
            <div key={t.id} className="rounded-2xl border border-slate-800 bg-slate-900/70 p-5">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="flex items-center gap-2.5">
                  <span
                    className={`rounded-lg px-2.5 py-1 text-xs font-semibold ${
                      t.kind === "Lockdown" ? "bg-rose-500/15 text-rose-300" : "bg-cyan-500/15 text-cyan-300"
                    }`}
                  >
                    {t.kind} · Flow #{t.flowId.toString()}
                  </span>
                  <span className="font-mono text-xs text-slate-300">Amount: {formatUnits(t.amount, 6)}</span>
                </div>
                <span className="inline-flex items-center gap-1 text-xs text-emerald-300">
                  <Clock className="h-3.5 w-3.5" />
                  Total latency: {formatLatency(t.totalLatencySec)}
                </span>
              </div>

              <div className="mt-4 grid gap-3 sm:grid-cols-3">
                <TxBox
                  step="1. Origin Tx (Base Sepolia)"
                  hash={t.originTxHash}
                  href={`https://sepolia.basescan.org/tx/${t.originTxHash}`}
                  sub="Initial Transfer event"
                />
                <TxBox
                  step="2. Reactive Tx (Lasna)"
                  hash={t.reactiveTxHash}
                  href={t.reactiveTxHash ? `https://lasna.reactscan.net/tx/${t.reactiveTxHash}` : undefined}
                  sub={`Origin → Lasna: ${formatLatency(t.reactiveLatencySec)}`}
                />
                <TxBox
                  step="3. Callback Tx (Base Sepolia)"
                  hash={t.callbackTxHash}
                  href={t.callbackTxHash ? `https://sepolia.basescan.org/tx/${t.callbackTxHash}` : undefined}
                  sub={`Lasna → Callback: ${formatLatency(t.callbackLatencySec)}`}
                />
              </div>
            </div>
          ))}

          {skipped.length > 0 && (
            <section className="rounded-2xl border border-slate-800 bg-slate-900/50 p-5">
              <h2 className="text-sm font-semibold text-white">Skipped Executions (<code>SplitSkipped</code>)</h2>
              <div className="mt-3 space-y-2">
                {skipped.map((s) => (
                  <div
                    key={s.id}
                    className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-800 bg-slate-950/60 px-4 py-2.5 text-xs"
                  >
                    <div>
                      <span className="font-semibold text-amber-300">Flow #{s.flowId.toString()}</span>
                      <span className="ml-2 text-slate-400">Reason: {s.reason}</span>
                    </div>
                    <a
                      href={`https://sepolia.basescan.org/tx/${s.txHash}`}
                      target="_blank"
                      rel="noreferrer"
                      className="inline-flex items-center gap-1 font-mono text-cyan-400 hover:text-cyan-300"
                    >
                      {shortAddr(s.txHash)}
                      <ArrowUpRight className="h-3.5 w-3.5" />
                    </a>
                  </div>
                ))}
              </div>
            </section>
          )}
        </div>
      )}
    </div>
  );
}

function TxBox({ step, hash, href, sub }: { step: string; hash?: string; href?: string; sub: string }) {
  return (
    <div className="rounded-xl border border-slate-800 bg-slate-950/70 p-3 text-xs">
      <div className="flex items-center justify-between text-slate-400">
        <span>{step}</span>
        <ArrowRight className="h-3 w-3 text-slate-600" />
      </div>
      <div className="mt-1.5">
        {href && hash ? (
          <a
            href={href}
            target="_blank"
            rel="noreferrer"
            className="inline-flex items-center gap-1 font-mono font-medium text-cyan-400 hover:text-cyan-300"
          >
            {shortAddr(hash)}
            <ArrowUpRight className="h-3.5 w-3.5" />
          </a>
        ) : (
          <span className="font-mono text-slate-500">Pending / not observed</span>
        )}
      </div>
      <div className="mt-1 text-[11px] text-slate-400">{sub}</div>
    </div>
  );
}
