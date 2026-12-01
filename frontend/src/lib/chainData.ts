import { type Address, type PublicClient, parseAbiItem, toHex } from "viem";

export type FlowBucketItem = {
  recipient: Address;
  bps: number;
  target: bigint;
  saved: bigint;
  reached: boolean;
};

export type UserFlow = {
  flowId: bigint;
  owner: Address;
  token: Address;
  flowType: 0 | 1 | 2;
  safeAddress: Address;
  overflowRecipient: Address;
  guardThreshold: bigint;
  blocklist: Address[];
  buckets: FlowBucketItem[];
  paused: boolean;
  deleted: boolean;
  createdBlock: bigint;
};

export type ExecutionTrace = {
  id: string;
  flowId: bigint;
  kind: "Split" | "Lockdown";
  originTxHash: `0x${string}`;
  reactiveTxHash?: `0x${string}`;
  callbackTxHash?: `0x${string}`;
  amount: bigint;
  originTime?: number;
  reactiveTime?: number;
  callbackTime?: number;
  reactiveLatencySec?: number;
  callbackLatencySec?: number;
  totalLatencySec?: number;
  sortBlock: bigint;
};

export type SkippedNotice = {
  id: string;
  flowId: bigint;
  reason: string;
  txHash: `0x${string}`;
  blockNumber: bigint;
};

const LOOKBACK_BLOCKS = 50000n;

const FLOW_CREATED_EVENT = parseAbiItem(
  "event FlowCreated(uint256 indexed flowId, address indexed owner, address indexed token, uint8 flowType, address safeAddress, address overflowRecipient, (address recipient, uint16 bps, uint256 target)[] buckets, uint256 guardThreshold, address[] blocklist)"
);
const FLOW_UPDATED_EVENT = parseAbiItem(
  "event FlowUpdated(uint256 indexed flowId, address indexed owner, bool paused)"
);
const FLOW_DELETED_EVENT = parseAbiItem(
  "event FlowDeleted(uint256 indexed flowId, address indexed owner, address indexed token, uint8 flowType)"
);
const SAFE_CHANGED_EVENT = parseAbiItem(
  "event SafeAddressChanged(uint256 indexed flowId, address indexed owner, address indexed newSafeAddress)"
);
const GOAL_PROGRESS_EVENT = parseAbiItem(
  "event GoalProgress(uint256 indexed flowId, uint256 indexed bucketId, uint256 saved, uint256 target)"
);
const GOAL_REACHED_EVENT = parseAbiItem(
  "event GoalReached(uint256 indexed flowId, uint256 indexed bucketId)"
);
const SPLIT_CALLBACK_REQUESTED_EVENT = parseAbiItem(
  "event SplitCallbackRequested(uint256 indexed flowId, address indexed owner, address indexed token, uint256 totalAmount, uint256 srcTxHash)"
);
const GUARD_CALLBACK_REQUESTED_EVENT = parseAbiItem(
  "event GuardCallbackRequested(uint256 indexed flowId, address indexed owner, address indexed token, address recipient, uint256 amount, uint256 srcTxHash)"
);
const SPLIT_EXECUTED_EVENT = parseAbiItem(
  "event SplitExecuted(uint256 indexed flowId, uint256 amount, uint256[] perBucketAmounts, uint256 txHash)"
);
const LOCKDOWN_TRIGGERED_EVENT = parseAbiItem(
  "event LockdownTriggered(uint256 indexed flowId, uint256 offendingTx, uint256 swept, uint256 timestamp)"
);
const SPLIT_SKIPPED_EVENT = parseAbiItem(
  "event SplitSkipped(uint256 indexed flowId, string reason)"
);

function uint256ToTxHash(val: bigint): `0x${string}` {
  return toHex(val, { size: 32 });
}

export async function fetchUserFlowsFromEvents(
  baseClient: PublicClient,
  registryAddr: Address,
  vaultAddr: Address | undefined,
  owner: Address
): Promise<UserFlow[]> {
  const latest = await baseClient.getBlockNumber();
  const fromBlock = latest > LOOKBACK_BLOCKS ? latest - LOOKBACK_BLOCKS : 0n;

  const [createdLogs, updatedLogs, deletedLogs, safeChangedLogs] = await Promise.all([
    baseClient.getLogs({
      address: registryAddr,
      event: FLOW_CREATED_EVENT,
      args: { owner },
      fromBlock,
      toBlock: latest,
    }),
    baseClient.getLogs({
      address: registryAddr,
      event: FLOW_UPDATED_EVENT,
      args: { owner },
      fromBlock,
      toBlock: latest,
    }),
    baseClient.getLogs({
      address: registryAddr,
      event: FLOW_DELETED_EVENT,
      args: { owner },
      fromBlock,
      toBlock: latest,
    }),
    baseClient.getLogs({
      address: registryAddr,
      event: SAFE_CHANGED_EVENT,
      args: { owner },
      fromBlock,
      toBlock: latest,
    }),
  ]);

  const map = new Map<bigint, UserFlow>();

  for (const l of createdLogs) {
    const flowId = l.args.flowId!;
    const rawBuckets = l.args.buckets ?? [];
    map.set(flowId, {
      flowId,
      owner,
      token: l.args.token!,
      flowType: Number(l.args.flowType ?? 0) as 0 | 1 | 2,
      safeAddress: l.args.safeAddress!,
      overflowRecipient: l.args.overflowRecipient!,
      guardThreshold: l.args.guardThreshold ?? 0n,
      blocklist: [...(l.args.blocklist ?? [])],
      buckets: rawBuckets.map((b) => ({
        recipient: b.recipient,
        bps: Number(b.bps),
        target: b.target,
        saved: 0n,
        reached: false,
      })),
      paused: false,
      deleted: false,
      createdBlock: l.blockNumber ?? 0n,
    });
  }

  for (const l of updatedLogs) {
    const f = map.get(l.args.flowId!);
    if (f) f.paused = Boolean(l.args.paused);
  }

  for (const l of deletedLogs) {
    const f = map.get(l.args.flowId!);
    if (f) {
      f.deleted = true;
      f.paused = true;
    }
  }

  for (const l of safeChangedLogs) {
    const f = map.get(l.args.flowId!);
    if (f && l.args.newSafeAddress) f.safeAddress = l.args.newSafeAddress;
  }

  if (vaultAddr && map.size > 0) {
    const [progressLogs, reachedLogs] = await Promise.all([
      baseClient.getLogs({
        address: vaultAddr,
        event: GOAL_PROGRESS_EVENT,
        fromBlock,
        toBlock: latest,
      }),
      baseClient.getLogs({
        address: vaultAddr,
        event: GOAL_REACHED_EVENT,
        fromBlock,
        toBlock: latest,
      }),
    ]);

    for (const l of progressLogs) {
      const f = map.get(l.args.flowId!);
      const idx = Number(l.args.bucketId ?? 0n);
      if (f && f.buckets[idx]) {
        f.buckets[idx].saved = l.args.saved ?? 0n;
      }
    }
    for (const l of reachedLogs) {
      const f = map.get(l.args.flowId!);
      const idx = Number(l.args.bucketId ?? 0n);
      if (f && f.buckets[idx]) {
        f.buckets[idx].reached = true;
      }
    }
  }

  return Array.from(map.values()).sort((a, b) => Number(b.flowId - a.flowId));
}

export async function fetchExecutionHistory(
  baseClient: PublicClient,
  reactiveClient: PublicClient | undefined,
  vaultAddr: Address | undefined,
  reactiveAddr: Address | undefined,
  owner: Address,
  ownerFlowIds: Set<string>
): Promise<{ traces: ExecutionTrace[]; skipped: SkippedNotice[] }> {
  const tracesMap = new Map<string, ExecutionTrace>();
  const skipped: SkippedNotice[] = [];

  const baseBlockTimeCache = new Map<string, number>();
  const reactiveBlockTimeCache = new Map<string, number>();

  const getBaseBlockTime = async (bn: bigint): Promise<number | undefined> => {
    const key = bn.toString();
    if (baseBlockTimeCache.has(key)) return baseBlockTimeCache.get(key);
    try {
      const b = await baseClient.getBlock({ blockNumber: bn });
      const ts = Number(b.timestamp);
      baseBlockTimeCache.set(key, ts);
      return ts;
    } catch {
      return undefined;
    }
  };

  const getReactiveBlockTime = async (bn: bigint): Promise<number | undefined> => {
    if (!reactiveClient) return undefined;
    const key = bn.toString();
    if (reactiveBlockTimeCache.has(key)) return reactiveBlockTimeCache.get(key);
    try {
      const b = await reactiveClient.getBlock({ blockNumber: bn });
      const ts = Number(b.timestamp);
      reactiveBlockTimeCache.set(key, ts);
      return ts;
    } catch {
      return undefined;
    }
  };

  if (reactiveClient && reactiveAddr) {
    const rLatest = await reactiveClient.getBlockNumber();
    const rFrom = rLatest > LOOKBACK_BLOCKS ? rLatest - LOOKBACK_BLOCKS : 0n;

    const [splitReqs, guardReqs] = await Promise.all([
      reactiveClient.getLogs({
        address: reactiveAddr,
        event: SPLIT_CALLBACK_REQUESTED_EVENT,
        args: { owner },
        fromBlock: rFrom,
        toBlock: rLatest,
      }),
      reactiveClient.getLogs({
        address: reactiveAddr,
        event: GUARD_CALLBACK_REQUESTED_EVENT,
        args: { owner },
        fromBlock: rFrom,
        toBlock: rLatest,
      }),
    ]);

    for (const l of splitReqs) {
      const flowId = l.args.flowId!;
      const originTxHash = uint256ToTxHash(l.args.srcTxHash!);
      const key = `${flowId.toString()}-${originTxHash}`;
      const rTime = l.blockNumber ? await getReactiveBlockTime(l.blockNumber) : undefined;
      tracesMap.set(key, {
        id: key,
        flowId,
        kind: "Split",
        originTxHash,
        reactiveTxHash: l.transactionHash,
        amount: l.args.totalAmount ?? 0n,
        reactiveTime: rTime,
        sortBlock: l.blockNumber ?? 0n,
      });
    }

    for (const l of guardReqs) {
      const flowId = l.args.flowId!;
      const originTxHash = uint256ToTxHash(l.args.srcTxHash!);
      const key = `${flowId.toString()}-${originTxHash}`;
      const rTime = l.blockNumber ? await getReactiveBlockTime(l.blockNumber) : undefined;
      tracesMap.set(key, {
        id: key,
        flowId,
        kind: "Lockdown",
        originTxHash,
        reactiveTxHash: l.transactionHash,
        amount: l.args.amount ?? 0n,
        reactiveTime: rTime,
        sortBlock: l.blockNumber ?? 0n,
      });
    }
  }

  if (vaultAddr) {
    const bLatest = await baseClient.getBlockNumber();
    const bFrom = bLatest > LOOKBACK_BLOCKS ? bLatest - LOOKBACK_BLOCKS : 0n;

    const [splitExecs, lockdowns, skippedLogs] = await Promise.all([
      baseClient.getLogs({
        address: vaultAddr,
        event: SPLIT_EXECUTED_EVENT,
        fromBlock: bFrom,
        toBlock: bLatest,
      }),
      baseClient.getLogs({
        address: vaultAddr,
        event: LOCKDOWN_TRIGGERED_EVENT,
        fromBlock: bFrom,
        toBlock: bLatest,
      }),
      baseClient.getLogs({
        address: vaultAddr,
        event: SPLIT_SKIPPED_EVENT,
        fromBlock: bFrom,
        toBlock: bLatest,
      }),
    ]);

    for (const l of splitExecs) {
      const flowId = l.args.flowId!;
      if (ownerFlowIds.size > 0 && !ownerFlowIds.has(flowId.toString())) continue;
      const originTxHash = uint256ToTxHash(l.args.txHash!);
      const key = `${flowId.toString()}-${originTxHash}`;
      const cTime = l.blockNumber ? await getBaseBlockTime(l.blockNumber) : undefined;
      const existing = tracesMap.get(key);
      if (existing) {
        existing.callbackTxHash = l.transactionHash;
        existing.callbackTime = cTime;
      } else {
        tracesMap.set(key, {
          id: key,
          flowId,
          kind: "Split",
          originTxHash,
          callbackTxHash: l.transactionHash,
          amount: l.args.amount ?? 0n,
          callbackTime: cTime,
          sortBlock: l.blockNumber ?? 0n,
        });
      }
    }

    for (const l of lockdowns) {
      const flowId = l.args.flowId!;
      if (ownerFlowIds.size > 0 && !ownerFlowIds.has(flowId.toString())) continue;
      const originTxHash = uint256ToTxHash(l.args.offendingTx!);
      const key = `${flowId.toString()}-${originTxHash}`;
      const cTime = Number(l.args.timestamp ?? 0n) || (l.blockNumber ? await getBaseBlockTime(l.blockNumber) : undefined);
      const existing = tracesMap.get(key);
      if (existing) {
        existing.callbackTxHash = l.transactionHash;
        existing.callbackTime = cTime;
        existing.amount = l.args.swept ?? existing.amount;
      } else {
        tracesMap.set(key, {
          id: key,
          flowId,
          kind: "Lockdown",
          originTxHash,
          callbackTxHash: l.transactionHash,
          amount: l.args.swept ?? 0n,
          callbackTime: cTime,
          sortBlock: l.blockNumber ?? 0n,
        });
      }
    }

    for (const l of skippedLogs) {
      const flowId = l.args.flowId!;
      if (ownerFlowIds.size > 0 && !ownerFlowIds.has(flowId.toString())) continue;
      skipped.push({
        id: `${l.transactionHash}-${l.logIndex}`,
        flowId,
        reason: l.args.reason ?? "skipped",
        txHash: l.transactionHash,
        blockNumber: l.blockNumber ?? 0n,
      });
    }
  }

  // Resolve origin tx timestamps and compute measured latencies
  const traces = Array.from(tracesMap.values());
  await Promise.all(
    traces.map(async (t) => {
      try {
        const receipt = await baseClient.getTransactionReceipt({ hash: t.originTxHash });
        t.originTime = await getBaseBlockTime(receipt.blockNumber);
      } catch {
        // origin tx may be outside RPC retention or unavailable
      }
      if (t.originTime !== undefined && t.reactiveTime !== undefined) {
        t.reactiveLatencySec = Math.max(0, t.reactiveTime - t.originTime);
      }
      if (t.reactiveTime !== undefined && t.callbackTime !== undefined) {
        t.callbackLatencySec = Math.max(0, t.callbackTime - t.reactiveTime);
      }
      if (t.originTime !== undefined && t.callbackTime !== undefined) {
        t.totalLatencySec = Math.max(0, t.callbackTime - t.originTime);
      }
    })
  );

  traces.sort((a, b) => Number(b.sortBlock - a.sortBlock));
  skipped.sort((a, b) => Number(b.blockNumber - a.blockNumber));

  return { traces, skipped };
}
