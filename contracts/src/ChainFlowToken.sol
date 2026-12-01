// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title ChainFlowToken
 * @notice Testnet-only ERC-20 faucet token (6 decimals) for demonstrating ChainFlow autopilot flows on Base Sepolia.
 */
contract ChainFlowToken is ERC20 {
    /// @notice Maximum tokens mintable per faucet call (100,000 cfUSD).
    uint256 public constant MAX_FAUCET_AMOUNT = 100_000e6;

    error FaucetAmountTooLarge();

    /**
     * @notice Initializes the ChainFlow Test USD token.
     */
    constructor() ERC20("ChainFlow Test USD", "cfUSD") {}

    /**
     * @notice Returns 6 decimals to match standard stablecoin formatting.
     * @return Token decimals (6).
     */
    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /**
     * @notice Mints testnet `cfUSD` to `to` for testing Split, Goal, and Guard flows.
     * @param to Recipient address.
     * @param amount Token amount (in 6-decimal base units, capped at `MAX_FAUCET_AMOUNT`).
     */
    function faucet(address to, uint256 amount) external {
        if (amount == 0 || amount > MAX_FAUCET_AMOUNT) revert FaucetAmountTooLarge();
        _mint(to, amount);
    }
}
