$ErrorActionPreference = "Stop"

$contractsDir = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $contractsDir
$envFile = Join-Path $contractsDir ".env"

if (Test-Path $envFile) {
    Get-Content $envFile | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith("#") -and $line.Contains("=")) {
            $parts = $line.Split("=", 2)
            $key = $parts[0].Trim()
            $val = $parts[1].Trim().Trim('"').Trim("'")
            [Environment]::SetEnvironmentVariable($key, $val)
        }
    }
}

$required = @("PRIVATE_KEY", "BASE_SEPOLIA_RPC_URL", "REACTIVE_LASNA_RPC_URL")
foreach ($k in $required) {
    if (-not [Environment]::GetEnvironmentVariable($k)) {
        throw "Missing required environment variable: $k (set it in contracts/.env)"
    }
}

$forge = "forge"
if (-not (Get-Command $forge -ErrorAction SilentlyContinue)) {
    $forge = Join-Path $env:USERPROFILE ".foundry\bin\forge.exe"
}
$cast = "cast"
if (-not (Get-Command $cast -ErrorAction SilentlyContinue)) {
    $cast = Join-Path $env:USERPROFILE ".foundry\bin\cast.exe"
}

function Get-BroadcastContractAddress($broadcastPath, $contractName) {
    if (-not (Test-Path $broadcastPath)) {
        throw "Broadcast file not found: $broadcastPath"
    }
    $json = Get-Content $broadcastPath -Raw | ConvertFrom-Json
    $match = $json.transactions | Where-Object { $_.transactionType -eq "CREATE" -and $_.contractName -eq $contractName } | Select-Object -Last 1
    if (-not $match -or -not $match.contractAddress) {
        throw "Could not find CREATE transaction for $contractName in $broadcastPath"
    }
    return $match.contractAddress
}

Push-Location $contractsDir
try {
    Write-Host "=== Step 1/4: Deploying FlowRegistry + ChainFlowToken (Mock USDC) on Base Sepolia (84532) ==="
    & $forge script "script/DeployRegistry.s.sol:DeployRegistry" --rpc-url $env:BASE_SEPOLIA_RPC_URL --broadcast
    if ($LASTEXITCODE -ne 0) { throw "DeployRegistry failed" }

    $regBroadcast = Join-Path $contractsDir "broadcast\DeployRegistry.s.sol\84532\run-latest.json"
    $flowRegistry = Get-BroadcastContractAddress $regBroadcast "FlowRegistry"
    $mockUsdc = Get-BroadcastContractAddress $regBroadcast "ChainFlowToken"
    $env:FLOW_REGISTRY = $flowRegistry
    $env:TOKEN_CONTRACT = $mockUsdc
    Write-Host "FlowRegistry:   $flowRegistry"
    Write-Host "Mock USDC:      $mockUsdc"

    Write-Host "=== Step 2/4: Deploying ChainFlowReactive on Reactive Lasna (5318007) ==="
    & $forge script "script/DeployReactive.s.sol:DeployReactive" --rpc-url $env:REACTIVE_LASNA_RPC_URL --broadcast
    if ($LASTEXITCODE -ne 0) { throw "DeployReactive failed" }

    $reactBroadcast = Join-Path $contractsDir "broadcast\DeployReactive.s.sol\5318007\run-latest.json"
    $chainFlowReactive = Get-BroadcastContractAddress $reactBroadcast "ChainFlowReactive"
    $env:REACTIVE_CONTRACT = $chainFlowReactive
    Write-Host "ChainFlowReactive: $chainFlowReactive"

    Write-Host "=== Step 3/4: Deploying FlowVault on Base Sepolia (84532) & binding on FlowRegistry ==="
    & $forge script "script/DeployVault.s.sol:DeployVault" --rpc-url $env:BASE_SEPOLIA_RPC_URL --broadcast
    if ($LASTEXITCODE -ne 0) { throw "DeployVault failed" }

    $vaultBroadcast = Join-Path $contractsDir "broadcast\DeployVault.s.sol\84532\run-latest.json"
    $flowVault = Get-BroadcastContractAddress $vaultBroadcast "FlowVault"
    $env:VAULT_CONTRACT = $flowVault
    Write-Host "FlowVault:      $flowVault"

    Write-Host "=== Step 4/4: Binding FlowVault on ChainFlowReactive (5318007) ==="
    & $forge script "script/BindVault.s.sol:BindVault" --rpc-url $env:REACTIVE_LASNA_RPC_URL --broadcast
    if ($LASTEXITCODE -ne 0) { throw "BindVault failed" }

    $deployerAddress = (& $cast wallet address --private-key $env:PRIVATE_KEY).Trim()
    $callbackProxy = if ($env:CALLBACK_PROXY) { $env:CALLBACK_PROXY } else { "0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6" }

    $deployment = [ordered]@{
        deployedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        deployer = $deployerAddress
        baseSepolia = [ordered]@{
            chainId = 84532
            callbackProxy = $callbackProxy
            flowRegistry = $flowRegistry
            flowVault = $flowVault
            mockUsdc = $mockUsdc
        }
        reactiveLasna = [ordered]@{
            chainId = 5318007
            systemContract = "0x8888888888888888888888888888888888888888"
            legacyCronEmitter = "0x0000000000000000000000000000000000fffFfF"
            chainFlowReactive = $chainFlowReactive
        }
    }

    $outPath = Join-Path $repoRoot "deployments.json"
    $deployment | ConvertTo-Json -Depth 5 | Set-Content -Path $outPath -Encoding UTF8
    Write-Host ""
    Write-Host "Deployment complete. Wrote addresses to $outPath"
}
finally {
    Pop-Location
}
