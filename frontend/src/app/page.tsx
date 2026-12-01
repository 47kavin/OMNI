"use client";

import Link from "next/link";
import { useAccount, useChainId, useConnect, useDisconnect, useSwitchChain } from "wagmi";
import { ArrowRight, CheckCircle2, FlaskConical, History, LayoutDashboard, PlusCircle, Shield, Wallet } from "lucide-react";
import { baseSepolia } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";
import { shortAddr } from "@/components/AppShell";

export default function ConnectPage() {
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { connect, connectors, isPending } = useConnect();
  const { disconnect } = useDisconnect();
  const { switchChain } = useSwitchChain();
  const { validRegistry, validVault, validReactive, validToken } = useContractAddresses();

  const onBaseSepolia = chainId === baseSepolia.id;
  const configured = Boolean(validRegistry && validVault);

  return (
    <div className="space-y-8">
      <section className="rounded-2xl border border-slate-800 bg-slate-900/70 p-6 sm:p-8">
        <div className="max-w-2xl">
          <span className="inline-flex items-center gap-1.5 rounded-full bg-cyan-500/10 px-3 py-1 text-xs font-medium text-cyan-300 ring-1 ring-cyan-500/20">
            Set It and Forget It · Reactive Omni Testnets
          </span>
          <h1 className="mt-4 text-3xl font-semibold tracking-tight text-white">
            Non-custodial wallet autopilot on Base Sepolia &amp; Reactive Lasna
          </h1>
          <p className="mt-2 text-sm text-slate-400">
            Configure Split, Goal, or Guard rules once. Your tokens stay in your wallet—`FlowVault` only pulls via{" "}
            <code className="text-slate-200">transferFrom</code> when `ChainFlowReactive` sends a verified callback.
          </p>
        </div>

        <div className="mt-6 flex flex-wrap items-center gap-3">
          {!isConnected ? (
            <button
              disabled={isPending || connectors.length === 0}
              onClick={() => connect({ connector: connectors[0] })}
              className="inline-flex items-center gap-2 rounded-xl bg-cyan-500 px-5 py-2.5 text-sm font-semibold text-slate-950 hover:bg-cyan-400 disabled:opacity-50"
            >
              <Wallet className="h-4 w-4" />
              {isPending ? "Connecting…" : "Connect Wallet"}
            </button>
          ) : (
            <>
              <div className="inline-flex items-center gap-2 rounded-xl border border-emerald-500/30 bg-emerald-500/10 px-4 py-2 text-sm font-medium text-emerald-300">
                <CheckCircle2 className="h-4 w-4" />
                Connected: <span className="font-mono">{shortAddr(address)}</span>
              </div>
              {!onBaseSepolia && (
                <button
                  onClick={() => switchChain({ chainId: baseSepolia.id })}
                  className="rounded-xl bg-amber-500 px-4 py-2 text-sm font-semibold text-slate-950 hover:bg-amber-400"
                >
                  Switch to Base Sepolia (84532)
                </button>
              )}
              <button
                onClick={() => disconnect()}
                className="rounded-xl border border-slate-700 px-4 py-2 text-sm text-slate-300 hover:bg-slate-800"
              >
                Disconnect
              </button>
            </>
          )}
        </div>

        <div className="mt-6 grid gap-3 sm:grid-cols-4">
          <StatusPill label="Wallet" ok={isConnected} text={isConnected ? shortAddr(address) : "Not connected"} />
          <StatusPill
            label="Network"
            ok={isConnected && onBaseSepolia}
            text={onBaseSepolia ? "Base Sepolia (84532)" : `Chain ${chainId || "—"}`}
          />
          <StatusPill
            label="Registry & Vault"
            ok={configured}
            text={configured ? "Configured" : "Set in Contracts"}
          />
          <StatusPill
            label="Reactive / Token"
            ok={Boolean(validReactive && validToken)}
            text={validReactive && validToken ? "Configured" : "Optional / Set in Contracts"}
          />
        </div>
      </section>

      <section className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <NavCard
          href="/create"
          icon={PlusCircle}
          title="2. Create Flow"
          desc="Guided ERC-20 approve + Split, Goal, and Guard flow templates."
        />
        <NavCard
          href="/dashboard"
          icon={LayoutDashboard}
          title="3. Dashboard"
          desc="Inspect active flows, buckets, and live goal progress from chain events."
        />
        <NavCard
          href="/history"
          icon={History}
          title="4. Execution History"
          desc="Trace Origin, Lasna Reactive, and Base Sepolia Callback txs + latency."
        />
        <NavCard
          href="/demo"
          icon={FlaskConical}
          title="5. Demo Panel"
          desc="Mint mock USDC and trigger Simulate Income or Simulate Drain."
        />
      </section>

      <section className="flex items-start gap-3 rounded-2xl border border-amber-500/20 bg-amber-500/5 p-4 text-xs text-amber-200/90">
        <Shield className="mt-0.5 h-4 w-4 shrink-0 text-amber-400" />
        <p>
          Guard protects the remaining funds the vault can reach (up to token allowance and{" "}
          <code>protectedCap</code>) and cannot reverse the first malicious transfer that already settled on Base
          Sepolia.
        </p>
      </section>
    </div>
  );
}

function StatusPill({ label, ok, text }: { label: string; ok: boolean; text: string }) {
  return (
    <div className="rounded-xl border border-slate-800 bg-slate-950/70 px-3.5 py-2.5 text-xs">
      <div className="text-slate-400">{label}</div>
      <div className={`mt-1 font-medium ${ok ? "text-emerald-400" : "text-slate-300"}`}>{text}</div>
    </div>
  );
}

function NavCard({
  href,
  icon: Icon,
  title,
  desc,
}: {
  href: string;
  icon: typeof PlusCircle;
  title: string;
  desc: string;
}) {
  return (
    <Link
      href={href}
      className="group flex flex-col justify-between rounded-2xl border border-slate-800 bg-slate-900/70 p-5 transition hover:border-cyan-500/40"
    >
      <div>
        <Icon className="h-5 w-5 text-cyan-400" />
        <h2 className="mt-3 text-sm font-semibold text-white">{title}</h2>
        <p className="mt-1 text-xs text-slate-400">{desc}</p>
      </div>
      <span className="mt-4 inline-flex items-center gap-1 text-xs font-medium text-cyan-400 group-hover:text-cyan-300">
        Open <ArrowRight className="h-3.5 w-3.5" />
      </span>
    </Link>
  );
}
