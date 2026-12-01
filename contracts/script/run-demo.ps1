param(
    [int]$TimeoutSeconds = 180
)

$ErrorActionPreference = "Stop"

$contractsDir = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $contractsDir
$envFile = Join-Path $contractsDir ".env"
$deploymentsPath = Join-Path $repoRoot "deployments.json"

if (Test-Path $envFile) {
    Get-Content $envFile | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith("#") -and $line.Contains("=")) {
            $parts = $line.Split("=", 2)
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $parts[1].Trim().Trim('"').Trim("'"))
        }
    }
}

if (-not (Test-Path $deploymentsPath)) {
    throw "Missing deployments.json at $deploymentsPath. Run .\contracts\script\deploy-all.ps1 first."
}

$dep = Get-Content $deploymentsPath -Raw | ConvertFrom-Json
$privateKey = $env:PRIVATE_KEY
$baseRpc = $env:BASE_SEPOLIA_RPC_URL
$lasnaRpc = $env:REACTIVE_LASNA_RPC_URL
if (-not $privateKey -or -not $baseRpc -or -not $lasnaRpc) {
    throw "Missing PRIVATE_KEY, BASE_SEPOLIA_RPC_URL, or REACTIVE_LASNA_RPC_URL"
}

$registry = $dep.baseSepolia.flowRegistry
$vault = $dep.baseSepolia.flowVault
$token = $dep.baseSepolia.mockUsdc
$reactive = $dep.reactiveLasna.chainFlowReactive

$cast = "cast"
if (-not (Get-Command $cast -ErrorAction SilentlyContinue)) {
    $cast = Join-Path $env:USERPROFILE ".foundry\bin\cast.exe"
}

$owner = (& $cast wallet address --private-key $privateKey).Trim()
$bucketA = "0x1111111111111111111111111111111111111111"
$goalWallet = "0x2222222222222222222222222222222222222222"
$overflowWallet = "0x3333333333333333333333333333333333333333"
$safeWallet = "0x4444444444444444444444444444444444444444"
$attacker = "0x000000000000000000000000000000000000dEaD"

function Invoke-Rpc($rpcUrl, $method, $params) {
    $body = @{ jsonrpc = "2.0"; id = 1; method = $method; params = $params } | ConvertTo-Json -Depth 10 -Compress
    $res = Invoke-RestMethod -Uri $rpcUrl -Method Post -ContentType "application/json" -Body $body
    if ($res.error) { throw "RPC error ($method): $($res.error.message)" }
    return $res.result
}

function Send-Tx($rpcUrl, $to, $sig, [string[]]$txArgs) {
    $out = & $cast send $to $sig @txArgs --rpc-url $rpcUrl --private-key $privateKey --json
    if ($LASTEXITCODE -ne 0) { throw "cast send failed for $sig" }
    return ($out | ConvertFrom-Json)
}

function Wait-CrossChainStep($label, $originTxHash, $lasnaFromBlock, $baseFromBlock, $lasnaTopic0, $baseTopic0, [int]$expectedCallbacks = 1) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $reactiveTxs = @()
    $callbackTxs = @()

    while ((Get-Date) -lt $deadline) {
        if ($reactiveTxs.Count -eq 0) {
            $rLogs = Invoke-Rpc $lasnaRpc "eth_getLogs" @(@{
                fromBlock = ("0x" + $lasnaFromBlock.ToString("x"))
                toBlock   = "latest"
                address   = $reactive
                topics    = @($lasnaTopic0)
            })
            foreach ($l in $rLogs) {
                $dataHex = $l.data.Substring(2)
                if ($dataHex.Length -ge 64) {
                    $srcTx = "0x" + $dataHex.Substring($dataHex.Length - 64).ToLower()
                    if ($srcTx -eq $originTxHash.ToLower()) {
                        $txh = $l.transactionHash.ToLower()
                        if ($reactiveTxs -notcontains $txh) { $reactiveTxs += $txh }
                    }
                }
            }
        }

        if ($callbackTxs.Count -lt $expectedCallbacks) {
            $bLogs = Invoke-Rpc $baseRpc "eth_getLogs" @(@{
                fromBlock = ("0x" + $baseFromBlock.ToString("x"))
                toBlock   = "latest"
                address   = $vault
                topics    = @($baseTopic0)
            })
            foreach ($l in $bLogs) {
                $dataHex = $l.data.Substring(2)
                $matched = $false
                if ($baseTopic0 -eq $script:splitExecutedTopic0 -and $dataHex.Length -ge 192) {
                    $srcTx = "0x" + $dataHex.Substring(128, 64).ToLower()
                    $matched = ($srcTx -eq $originTxHash.ToLower())
                } elseif ($baseTopic0 -eq $script:lockdownTopic0 -and $dataHex.Length -ge 64) {
                    $srcTx = "0x" + $dataHex.Substring(0, 64).ToLower()
                    $matched = ($srcTx -eq $originTxHash.ToLower())
                }
                if ($matched) {
                    $txh = $l.transactionHash.ToLower()
                    if ($callbackTxs -notcontains $txh) { $callbackTxs += $txh }
                }
            }
        }

        if ($reactiveTxs.Count -ge 1 -and $callbackTxs.Count -ge $expectedCallbacks) { break }
        Start-Sleep -Seconds 3
    }

    return [pscustomobject]@{
        Step        = $label
        OriginTx    = $originTxHash.ToLower()
        ReactiveTxs = $reactiveTxs
        CallbackTxs = $callbackTxs
    }
}

$splitReqTopic0 = (& $cast keccak "SplitCallbackRequested(uint256,address,address,uint256,uint256)").Trim()
$guardReqTopic0 = (& $cast keccak "GuardCallbackRequested(uint256,address,address,address,uint256,uint256)").Trim()
$script:splitExecutedTopic0 = (& $cast keccak "SplitExecuted(uint256,uint256,uint256[],uint256)").Trim()
$script:lockdownTopic0 = (& $cast keccak "LockdownTriggered(uint256,uint256,uint256,uint256)").Trim()

Write-Host "Owner wallet: $owner"
Write-Host "1) Approving FlowVault for cfUSD..."
$maxUint = "115792089237316195423570985008687907853269984665640564039457584007913129639935"
$null = Send-Tx $baseRpc $token "approve(address,uint256)" @($vault, $maxUint)

Write-Host "2) Creating Split, Goal, and Guard flows in FlowRegistry..."
$zeroAddr = "0x0000000000000000000000000000000000000000"
$null = Send-Tx $baseRpc $registry "createFlow(uint8,address,address,address,(address,uint16,uint256)[],uint256,uint256,address[])" @(
    "0", $token, $zeroAddr, $zeroAddr, "[($bucketA,3000,0),($owner,7000,0)]", "0", "0", "[]"
)
$null = Send-Tx $baseRpc $registry "createFlow(uint8,address,address,address,(address,uint16,uint256)[],uint256,uint256,address[])" @(
    "1", $token, $zeroAddr, $overflowWallet, "[($goalWallet,5000,300000000),($owner,5000,0)]", "0", "0", "[]"
)
$null = Send-Tx $baseRpc $registry "createFlow(uint8,address,address,address,(address,uint16,uint256)[],uint256,uint256,address[])" @(
    "2", $token, $safeWallet, $zeroAddr, "[]", "400000000", "1000000000", "[]"
)

Write-Host "Waiting 10s for Lasna subscriptions to settle..."
Start-Sleep -Seconds 10

$rows = @()

# Demo 1: Income -> Split + Goal progress #1 (400 cfUSD)
$lasnaBlock = [Convert]::ToUInt64((Invoke-Rpc $lasnaRpc "eth_blockNumber" @()), 16)
$baseBlock = [Convert]::ToUInt64((Invoke-Rpc $baseRpc "eth_blockNumber" @()), 16)
Write-Host "3) Sending Income #1 (400 cfUSD) -> Split + Goal progress..."
$tx1 = Send-Tx $baseRpc $token "faucet(address,uint256)" @($owner, "400000000")
$rows += Wait-CrossChainStep "Income #1 (Split + Goal Progress)" $tx1.transactionHash $lasnaBlock $baseBlock $splitReqTopic0 $script:splitExecutedTopic0 2

# Demo 2: Income -> Goal fills (300 cfUSD) + Overflow (400 cfUSD)
$lasnaBlock = [Convert]::ToUInt64((Invoke-Rpc $lasnaRpc "eth_blockNumber" @()), 16)
$baseBlock = [Convert]::ToUInt64((Invoke-Rpc $baseRpc "eth_blockNumber" @()), 16)
Write-Host "4) Sending Income #2 (400 cfUSD) -> Goal Reached + Overflow..."
$tx2 = Send-Tx $baseRpc $token "faucet(address,uint256)" @($owner, "400000000")
$rows += Wait-CrossChainStep "Income #2 (Split + Goal Reached + Overflow)" $tx2.transactionHash $lasnaBlock $baseBlock $splitReqTopic0 $script:splitExecutedTopic0 2

# Demo 3: Drain attempt (450 cfUSD >= 400 threshold) -> Guard Lockdown
$lasnaBlock = [Convert]::ToUInt64((Invoke-Rpc $lasnaRpc "eth_blockNumber" @()), 16)
$baseBlock = [Convert]::ToUInt64((Invoke-Rpc $baseRpc "eth_blockNumber" @()), 16)
Write-Host "5) Simulating Drain (450 cfUSD to $attacker) -> Guard Lockdown..."
$tx3 = Send-Tx $baseRpc $token "transfer(address,uint256)" @($attacker, "450000000")
$rows += Wait-CrossChainStep "Drain Attempt -> Guard Lockdown" $tx3.transactionHash $lasnaBlock $baseBlock $guardReqTopic0 $script:lockdownTopic0 1

# Write evidence.md (Order: Origin Tx, Reactive Tx, Callback Tx)
$lines = @(
    "# ChainFlow Testnet Evidence",
    "",
    "Executed at: $((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))",
    "",
    "- **Base Sepolia (84532)** FlowRegistry: ``$registry``",
    "- **Base Sepolia (84532)** FlowVault: ``$vault``",
    "- **Base Sepolia (84532)** Mock USDC (cfUSD): ``$token``",
    "- **Reactive Lasna (5318007)** ChainFlowReactive: ``$reactive``",
    "",
    "| Step | Origin Tx (Base Sepolia) | Reactive Tx (Lasna) | Callback Tx (Base Sepolia) |",
    "| :--- | :--- | :--- | :--- |"
)

$bt = [string][char]96
foreach ($r in $rows) {
    $oShort = $r.OriginTx.Substring(0, 10)
    $oLink = "[$bt$oShort...$bt](https://sepolia.basescan.org/tx/$($r.OriginTx))"
    if ($r.ReactiveTxs.Count -eq 0) {
        $rLinks = "TIMEOUT"
    } else {
        $rParts = foreach ($txh in $r.ReactiveTxs) {
            $s = $txh.Substring(0, 10)
            "[$bt$s...$bt](https://lasna.reactscan.net/tx/$txh)"
        }
        $rLinks = $rParts -join "<br>"
    }
    if ($r.CallbackTxs.Count -eq 0) {
        $cLinks = "TIMEOUT"
    } else {
        $cParts = foreach ($txh in $r.CallbackTxs) {
            $s = $txh.Substring(0, 10)
            "[$bt$s...$bt](https://sepolia.basescan.org/tx/$txh)"
        }
        $cLinks = $cParts -join "<br>"
    }
    $lines += "| $($r.Step) | $oLink | $rLinks | $cLinks |"
}

$lines += ""
$lines += "## Full Transaction Hashes (Origin -> Reactive -> Callback)"
$lines += ""
foreach ($r in $rows) {
    $rFull = if ($r.ReactiveTxs.Count -eq 0) { "TIMEOUT" } else { (($r.ReactiveTxs | ForEach-Object { "$bt$_$bt" }) -join ", ") }
    $cFull = if ($r.CallbackTxs.Count -eq 0) { "TIMEOUT" } else { (($r.CallbackTxs | ForEach-Object { "$bt$_$bt" }) -join ", ") }
    $lines += "### $($r.Step)"
    $lines += "1. **Origin Tx (Base Sepolia):** $bt$($r.OriginTx)$bt"
    $lines += "2. **Reactive Tx (Lasna):** $rFull"
    $lines += "3. **Callback Tx (Base Sepolia):** $cFull"
    $lines += ""
}

$evidencePath = Join-Path $repoRoot "evidence.md"
$lines -join "`n" | Set-Content -Path $evidencePath -Encoding UTF8
Write-Host ""
Write-Host "Saved all tx hashes (Origin -> Reactive -> Callback) to $evidencePath"
