"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useState, type ReactNode } from "react";
import { useAccount, useChainId, useConnect, useDisconnect, useSwitchChain } from "wagmi";
import { Activity, FlaskConical, History, LayoutDashboard, PlusCircle, Settings, Wallet } from "lucide-react";
import { BASE_SEPOLIA_CALLBACK_PROXY, OMNI_SYSTEM_CONTRACT, baseSepolia } from "@/lib/contracts";
import { useContractAddresses } from "@/lib/addresses";

const NAV_ITEMS = [
  { href: "/", label: "Wallet", icon: Wallet },
  { href: "/create", label: "Create Flow", icon: PlusCircle },
  { href: "/dashboard", label: "Dashboard", icon: LayoutDashboard },
  { href: "/history", label: "Execution History", icon: History },
  { href: "/demo", label: "Demo Panel", icon: FlaskConical },
];

export function shortAddr(addr?: string) {
  if (!addr || addr.length < 10) return addr || "—";
  return `${addr.slice(0, 6)}…${addr.slice(-4)}`;
}

export function AppShell({ children }: { children: ReactNode }) {
  const pathname = usePathname();
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { connect, connectors, isPending: isConnecting } = useConnect();
  const { disconnect } = useDisconnect();
  const { switchChain } = useSwitchChain();
  const { addresses, setAddresses } = useContractAddresses();

  const [showSettings, setShowSettings] = useState(false);
  const [draft, setDraft] = useState(addresses);

  const openSettings = () => {
    setDraft(addresses);
    setShowSettings((v) => !v);
  };

  const saveSettings = () => {
    setAddresses(draft);
    setShowSettings(false);
  };

  return (
    <div className="min-h-screen bg-[#070b14] text-slate-100">
      <header className="sticky top-0 z-20 border-b border-slate-800/80 bg-[#070b14]/90 backdrop-blur">
        <div className="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-3 px-4 py-3 sm:px-6">
          <div className="flex items-center gap-3">
            <Link href="/" className="flex items-center gap-2 font-semibold text-white">
              <span className="flex h-8 w-8 items-center justify-center rounded-lg bg-cyan-500/15 text-cyan-400 ring-1 ring-cyan-500/30">
                <Activity className="h-4 w-4" />
              </span>
              <span>ChainFlow</span>
            </Link>
            <span className="hidden rounded-full bg-cyan-500/10 px-2 py-0.5 text-[11px] font-medium text-cyan-300 ring-1 ring-cyan-500/20 sm:inline">
              Base Sepolia ↔ Lasna
            </span>
          </div>

          <nav className="flex flex-wrap items-center gap-1">
            {NAV_ITEMS.map(({ href, label, icon: Icon }) => {
              const active = pathname === href;
              return (
                <Link
                  key={href}
                  href={href}
                  className={`inline-flex items-center gap-1.5 rounded-lg px-3 py-1.5 text-xs font-medium transition ${
                    active
                      ? "bg-cyan-500/15 text-cyan-300 ring-1 ring-cyan-500/30"
                      : "text-slate-400 hover:bg-slate-800/70 hover:text-slate-200"
                  }`}
                >
                  <Icon className="h-3.5 w-3.5" />
                  {label}
                </Link>
              );
            })}
          </nav>

          <div className="flex items-center gap-2">
            <button
              onClick={openSettings}
              className="inline-flex items-center gap-1 rounded-lg border border-slate-700 bg-slate-900 px-2.5 py-1.5 text-xs text-slate-300 hover:border-slate-600 hover:text-white"
            >
              <Settings className="h-3.5 w-3.5" />
              Contracts
            </button>

            {isConnected && chainId !== baseSepolia.id && (
              <button
                onClick={() => switchChain({ chainId: baseSepolia.id })}
                className="rounded-lg bg-amber-500/15 px-2.5 py-1.5 text-xs font-medium text-amber-300 ring-1 ring-amber-500/30 hover:bg-amber-500/25"
              >
                Switch Base Sepolia
              </button>
            )}

            {isConnected ? (
              <button
                onClick={() => disconnect()}
                className="inline-flex items-center gap-1.5 rounded-lg border border-emerald-500/30 bg-emerald-500/10 px-3 py-1.5 text-xs font-medium text-emerald-300 hover:bg-emerald-500/20"
              >
                <Wallet className="h-3.5 w-3.5" />
                {shortAddr(address)}
              </button>
            ) : (
              <button
                disabled={isConnecting || connectors.length === 0}
                onClick={() => connect({ connector: connectors[0] })}
                className="inline-flex items-center gap-1.5 rounded-lg bg-cyan-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-cyan-400 disabled:opacity-50"
              >
                <Wallet className="h-3.5 w-3.5" />
                {isConnecting ? "Connecting…" : "Connect"}
              </button>
            )}
          </div>
        </div>

        {showSettings && (
          <div className="border-t border-slate-800 bg-slate-900/95 px-4 py-4 sm:px-6">
            <div className="mx-auto max-w-6xl space-y-3">
              <div className="flex flex-wrap items-center justify-between gap-2 text-xs text-slate-400">
                <span className="font-semibold text-white">Testnet Contract Addresses (stored locally)</span>
                <span>
                  Omni System: <code className="text-cyan-300">{OMNI_SYSTEM_CONTRACT}</code> · Proxy:{" "}
                  <code className="text-cyan-300">{BASE_SEPOLIA_CALLBACK_PROXY}</code>
                </span>
              </div>
              <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
                <label className="text-xs text-slate-300">
                  FlowRegistry (Base Sepolia)
                  <input
                    value={draft.registry}
                    onChange={(e) => setDraft({ ...draft, registry: e.target.value })}
                    placeholder="0x..."
                    className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
                  />
                </label>
                <label className="text-xs text-slate-300">
                  FlowVault (Base Sepolia)
                  <input
                    value={draft.vault}
                    onChange={(e) => setDraft({ ...draft, vault: e.target.value })}
                    placeholder="0x..."
                    className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
                  />
                </label>
                <label className="text-xs text-slate-300">
                  ChainFlowReactive (Lasna)
                  <input
                    value={draft.reactive}
                    onChange={(e) => setDraft({ ...draft, reactive: e.target.value })}
                    placeholder="0x..."
                    className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
                  />
                </label>
                <label className="text-xs text-slate-300">
                  Mock USDC / Token (Base Sepolia)
                  <input
                    value={draft.token}
                    onChange={(e) => setDraft({ ...draft, token: e.target.value })}
                    placeholder="0x..."
                    className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 font-mono text-xs text-white focus:border-cyan-500 focus:outline-none"
                  />
                </label>
              </div>
              <div className="flex justify-end gap-2">
                <button
                  onClick={() => setShowSettings(false)}
                  className="rounded-lg px-3 py-1.5 text-xs text-slate-400 hover:text-white"
                >
                  Cancel
                </button>
                <button
                  onClick={saveSettings}
                  className="rounded-lg bg-cyan-500 px-3.5 py-1.5 text-xs font-semibold text-slate-950 hover:bg-cyan-400"
                >
                  Save
                </button>
              </div>
            </div>
          </div>
        )}
      </header>

      <main className="mx-auto max-w-6xl px-4 py-8 sm:px-6">{children}</main>
    </div>
  );
}
