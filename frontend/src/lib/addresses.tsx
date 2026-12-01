"use client";

import { createContext, useContext, useEffect, useState, type ReactNode } from "react";
import { isAddress, type Address } from "viem";
import { DEFAULT_ADDRESSES } from "@/lib/contracts";

export type ContractAddresses = {
  registry: string;
  vault: string;
  reactive: string;
  token: string;
};

type AddressContextValue = {
  addresses: ContractAddresses;
  setAddresses: (next: ContractAddresses) => void;
  validRegistry?: Address;
  validVault?: Address;
  validReactive?: Address;
  validToken?: Address;
};

const STORAGE_KEY = "chainflow_omni_addresses_v2";

const AddressContext = createContext<AddressContextValue | null>(null);

export function AddressProvider({ children }: { children: ReactNode }) {
  const [addresses, setAddressesState] = useState<ContractAddresses>(DEFAULT_ADDRESSES);

  useEffect(() => {
    try {
      const raw = localStorage.getItem(STORAGE_KEY);
      if (raw) {
        const parsed = JSON.parse(raw) as Partial<ContractAddresses>;
        setAddressesState((prev) => ({
          registry: parsed.registry ?? prev.registry,
          vault: parsed.vault ?? prev.vault,
          reactive: parsed.reactive ?? prev.reactive,
          token: parsed.token ?? prev.token,
        }));
      }
    } catch {
      // ignore storage errors
    }
  }, []);

  const setAddresses = (next: ContractAddresses) => {
    const trimmed = {
      registry: next.registry.trim(),
      vault: next.vault.trim(),
      reactive: next.reactive.trim(),
      token: next.token.trim(),
    };
    setAddressesState(trimmed);
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(trimmed));
    } catch {
      // ignore storage errors
    }
  };

  return (
    <AddressContext.Provider
      value={{
        addresses,
        setAddresses,
        validRegistry: isAddress(addresses.registry) ? (addresses.registry as Address) : undefined,
        validVault: isAddress(addresses.vault) ? (addresses.vault as Address) : undefined,
        validReactive: isAddress(addresses.reactive) ? (addresses.reactive as Address) : undefined,
        validToken: isAddress(addresses.token) ? (addresses.token as Address) : undefined,
      }}
    >
      {children}
    </AddressContext.Provider>
  );
}

export function useContractAddresses() {
  const ctx = useContext(AddressContext);
  if (!ctx) throw new Error("useContractAddresses must be used inside AddressProvider");
  return ctx;
}
