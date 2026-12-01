import { defineChain, type Address } from "viem";
import { baseSepolia } from "viem/chains";

export const reactiveLasna = defineChain({
  id: 5318007,
  name: "Reactive Lasna",
  nativeCurrency: {
    decimals: 18,
    name: "Lasna REACT",
    symbol: "lREACT",
  },
  rpcUrls: {
    default: {
      http: ["https://lasna-rpc.rnk.dev/"],
    },
  },
  blockExplorers: {
    default: {
      name: "Reactscan",
      url: "https://lasna.reactscan.net",
    },
  },
  testnet: true,
});

export { baseSepolia };

export const OMNI_SYSTEM_CONTRACT: Address = "0x8888888888888888888888888888888888888888";
export const BASE_SEPOLIA_CALLBACK_PROXY: Address = "0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6";

export const DEFAULT_ADDRESSES = {
  registry: process.env.NEXT_PUBLIC_FLOW_REGISTRY || "",
  vault: process.env.NEXT_PUBLIC_FLOW_VAULT || "",
  reactive: process.env.NEXT_PUBLIC_CHAINFLOW_REACTIVE || "",
  token: process.env.NEXT_PUBLIC_TOKEN_ADDRESS || "",
};

export const FLOW_REGISTRY_ABI = [
  {
    type: "function",
    name: "createFlow",
    stateMutability: "nonpayable",
    inputs: [
      { name: "flowType", type: "uint8" },
      { name: "token", type: "address" },
      { name: "safeAddress", type: "address" },
      { name: "overflowRecipient", type: "address" },
      {
        name: "buckets",
        type: "tuple[]",
        components: [
          { name: "recipient", type: "address" },
          { name: "bps", type: "uint16" },
          { name: "target", type: "uint256" },
        ],
      },
      { name: "guardThreshold", type: "uint256" },
      { name: "protectedCap", type: "uint256" },
      { name: "blocklist", type: "address[]" },
    ],
    outputs: [{ name: "flowId", type: "uint256" }],
  },
  {
    type: "function",
    name: "pauseFlow",
    stateMutability: "nonpayable",
    inputs: [{ name: "flowId", type: "uint256" }],
    outputs: [],
  },
  {
    type: "function",
    name: "resumeFlow",
    stateMutability: "nonpayable",
    inputs: [{ name: "flowId", type: "uint256" }],
    outputs: [],
  },
  {
    type: "function",
    name: "deleteFlow",
    stateMutability: "nonpayable",
    inputs: [{ name: "flowId", type: "uint256" }],
    outputs: [],
  },
  {
    type: "function",
    name: "requestSafeAddressChange",
    stateMutability: "nonpayable",
    inputs: [
      { name: "flowId", type: "uint256" },
      { name: "newSafeAddress", type: "address" },
    ],
    outputs: [],
  },
  {
    type: "function",
    name: "executeSafeAddressChange",
    stateMutability: "nonpayable",
    inputs: [{ name: "flowId", type: "uint256" }],
    outputs: [],
  },
  {
    type: "function",
    name: "pendingSafeChanges",
    stateMutability: "view",
    inputs: [{ name: "flowId", type: "uint256" }],
    outputs: [
      { name: "newSafeAddress", type: "address" },
      { name: "executeAfter", type: "uint256" },
    ],
  },
  {
    type: "event",
    name: "FlowCreated",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "token", type: "address", indexed: true },
      { name: "flowType", type: "uint8", indexed: false },
      { name: "safeAddress", type: "address", indexed: false },
      { name: "overflowRecipient", type: "address", indexed: false },
      {
        name: "buckets",
        type: "tuple[]",
        indexed: false,
        components: [
          { name: "recipient", type: "address" },
          { name: "bps", type: "uint16" },
          { name: "target", type: "uint256" },
        ],
      },
      { name: "guardThreshold", type: "uint256", indexed: false },
      { name: "blocklist", type: "address[]", indexed: false },
    ],
  },
  {
    type: "event",
    name: "FlowUpdated",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "paused", type: "bool", indexed: false },
    ],
  },
  {
    type: "event",
    name: "FlowDeleted",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "token", type: "address", indexed: true },
      { name: "flowType", type: "uint8", indexed: false },
    ],
  },
  {
    type: "event",
    name: "SafeAddressChanged",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "newSafeAddress", type: "address", indexed: true },
    ],
  },
] as const;

export const FLOW_VAULT_ABI = [
  {
    type: "function",
    name: "saved",
    stateMutability: "view",
    inputs: [
      { name: "flowId", type: "uint256" },
      { name: "bucketId", type: "uint256" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "event",
    name: "SplitExecuted",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "amount", type: "uint256", indexed: false },
      { name: "perBucketAmounts", type: "uint256[]", indexed: false },
      { name: "txHash", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "SplitSkipped",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "reason", type: "string", indexed: false },
    ],
  },
  {
    type: "event",
    name: "GoalProgress",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "bucketId", type: "uint256", indexed: true },
      { name: "saved", type: "uint256", indexed: false },
      { name: "target", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "GoalReached",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "bucketId", type: "uint256", indexed: true },
    ],
  },
  {
    type: "event",
    name: "LockdownTriggered",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "offendingTx", type: "uint256", indexed: false },
      { name: "swept", type: "uint256", indexed: false },
      { name: "timestamp", type: "uint256", indexed: false },
    ],
  },
] as const;

export const CHAINFLOW_REACTIVE_ABI = [
  {
    type: "event",
    name: "SplitCallbackRequested",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "token", type: "address", indexed: true },
      { name: "totalAmount", type: "uint256", indexed: false },
      { name: "srcTxHash", type: "uint256", indexed: false },
    ],
  },
  {
    type: "event",
    name: "GuardCallbackRequested",
    inputs: [
      { name: "flowId", type: "uint256", indexed: true },
      { name: "owner", type: "address", indexed: true },
      { name: "token", type: "address", indexed: true },
      { name: "recipient", type: "address", indexed: false },
      { name: "amount", type: "uint256", indexed: false },
      { name: "srcTxHash", type: "uint256", indexed: false },
    ],
  },
] as const;

export const ERC20_FAUCET_ABI = [
  {
    type: "function",
    name: "symbol",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "string" }],
  },
  {
    type: "function",
    name: "decimals",
    stateMutability: "view",
    inputs: [],
    outputs: [{ name: "", type: "uint8" }],
  },
  {
    type: "function",
    name: "balanceOf",
    stateMutability: "view",
    inputs: [{ name: "account", type: "address" }],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [
      { name: "owner", type: "address" },
      { name: "spender", type: "address" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [
      { name: "spender", type: "address" },
      { name: "value", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "transfer",
    stateMutability: "nonpayable",
    inputs: [
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "faucet",
    stateMutability: "nonpayable",
    inputs: [
      { name: "to", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [],
  },
] as const;
