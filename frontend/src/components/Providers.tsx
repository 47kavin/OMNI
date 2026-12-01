"use client";

import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState, type ReactNode } from "react";
import { WagmiProvider, createConfig, http, injected } from "wagmi";
import { baseSepolia, reactiveLasna } from "@/lib/contracts";
import { AddressProvider } from "@/lib/addresses";

export const wagmiConfig = createConfig({
  chains: [baseSepolia, reactiveLasna],
  connectors: [injected()],
  transports: {
    [baseSepolia.id]: http("https://sepolia.base.org"),
    [reactiveLasna.id]: http("https://lasna-rpc.rnk.dev/"),
  },
  ssr: true,
});

export function Providers({ children }: { children: ReactNode }) {
  const [queryClient] = useState(() => new QueryClient());

  return (
    <WagmiProvider config={wagmiConfig}>
      <QueryClientProvider client={queryClient}>
        <AddressProvider>{children}</AddressProvider>
      </QueryClientProvider>
    </WagmiProvider>
  );
}
