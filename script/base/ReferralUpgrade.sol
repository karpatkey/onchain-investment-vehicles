// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {
    TimelockControllerUpgradeable
} from "@openzeppelin/contracts-upgradeable/governance/TimelockControllerUpgradeable.sol";

/// @title  ReferralUpgrade
/// @notice The live production funds that can opt into referral codes, and the exact calls that upgrade each one to the
///         `KpkSharesReferral` mastercopy through its real admin. Shared by `script/ReferralUpgradeBatches.s.sol`,
///         which writes the Safe batches, and `test/ReferralUpgradeFork.t.sol`, which executes them on forks: what is
///         signed is what was tested.
/// @dev    Registry read on-chain 2026-12-14 (`DEFAULT_ADMIN_ROLE` holder per fund, timelock `getMinDelay()`, OIV Safe
///         `PROPOSER_ROLE`, open `EXECUTOR_ROLE`); the fork test re-asserts every field against chain state.
///         Every fund's implementation runs `src/kpkShares.sol` byte-identical to this tree (Sourcify-verified sources;
///         the two unverified Robinhood implementations match Bluechip's runtime with `__self` and metadata masked).
library ReferralUpgrade {
    struct Fund {
        string name;
        uint256 chainId;
        address shares;
        /// @dev `DEFAULT_ADMIN_ROLE` holder: a `TimelockController` when `timelocked`, else a Safe that upgrades directly.
        address admin;
        bool timelocked;
    }

    /// @notice OIV governance Safe: `PROPOSER_ROLE` and `CANCELLER_ROLE` on every fund timelock, on Ethereum and Robinhood.
    address internal constant OIV_SAFE = 0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537;

    /// @notice One salt for every referral-upgrade operation; operation ids still differ per timelock and target.
    bytes32 internal constant SALT = keccak256("kpk-referral-upgrade-v1");

    /// @notice Every fund timelock's `getMinDelay()` (3 days). Scheduling with less reverts.
    uint256 internal constant MIN_DELAY = 259_200;

    /// @notice `DeployKpkSharesReferral.EXPECTED_REFERRAL_MASTERCOPY`, repeated because a library cannot read another
    ///         contract's constant; `test/ReferralUpgradeFork.t.sol` asserts the two are equal.
    address internal constant MASTERCOPY = 0xc130bE3d9B02e56f05CFC4127B0D4d161f7cdfbA;

    function mastercopy() internal pure returns (address) {
        return MASTERCOPY;
    }

    function funds() internal pure returns (Fund[] memory f) {
        f = new Fund[](10);
        f[0] = Fund(
            "ETH-Alpha", 1, 0xED01a1Fe4e020Ca901F43E17B6203A7e0cEa818C, 0x08a120CDce3A07c437cc46c5772A498ddC9b680C, true
        );
        f[1] = Fund(
            "USD-Alpha", 1, 0x6D1a4C0878aD24793b1655ae1f78Cfa4522Ba765, 0x28F3e7A4c36f297686C4Ee89d7046B0763351bDc, true
        );
        f[2] = Fund(
            "WBTC-Carry",
            1,
            0xf180800f239f0ea0ED2F8156581fac2984cEe389,
            0x580CD4b59Da5C54BfB7C49F7808Cbb01049f7FBd,
            true
        );
        f[3] = Fund(
            "XAUt-Carry",
            1,
            0xDa35793Dc733fEFfb294938F95ff3B593170f9F8,
            0xaae5c4b02c49638e7Cd7287A10b0Ecb56e3BE453,
            true
        );
        f[4] = Fund(
            "XAUt-YO-Carry",
            1,
            0x0ebE43Ea0A56270C6d2F0C15Ca9DC2B7161455F6,
            0x5014b5e5f74841962f8037B8f4C461FE906c5EA6,
            true
        );
        f[5] = Fund(
            "cbBTC-Carry",
            1,
            0xA9F836AfefAc083262113A7EF1FD01051Cd579bc,
            0x3a8FEf5148ECecfF7e792cd67F3D3Ac4Cf7Cdc4d,
            true
        );
        f[6] = Fund(
            "Bluechip-Stocks",
            4663,
            0x71090CBec2698880DA62A4B45D29E4518Bf23C99,
            0x35494534943457c9bCA309f0075BEEC8432E7226,
            true
        );
        f[7] = Fund(
            "ETH-USD",
            4663,
            0xc71911FbDB63Dfb562c77ba65fEeBB2fb87F9F5a,
            0xE3Be505EE3897F2212BA904c2Aa2B61A84207Dd4,
            true
        );
        f[8] = Fund(
            "SPY", 4663, 0xA4477720a2216B54Acc3db83556820e466257b85, 0xdDcd8aa130E4D2c294650FC090AbDE1F47E06C19, true
        );
        f[9] = Fund(
            "HYPE-Split",
            999,
            0x23E32523b4a36C5Eed07aA83c3bDC02bd74D1579,
            0x057d085016eCF9d50dF85a6B99caB73Ad634E8e1,
            false
        );
    }

    function fundByName(string memory name) internal pure returns (Fund memory) {
        Fund[] memory f = funds();
        for (uint256 i = 0; i < f.length; i++) {
            if (keccak256(bytes(f[i].name)) == keccak256(bytes(name))) return f[i];
        }
        revert(string.concat("ReferralUpgrade: unknown fund ", name));
    }

    /// @notice The call the fund's admin makes on the shares proxy: no initializer, the referral subclass adds no state.
    function upgradeCall() internal pure returns (bytes memory) {
        return abi.encodeCall(UUPSUpgradeable.upgradeToAndCall, (mastercopy(), ""));
    }

    /// @notice Sent by the OIV Safe to `fund.admin` (the fund's timelock).
    function scheduleCall(Fund memory fund) internal pure returns (bytes memory) {
        return abi.encodeCall(
            TimelockControllerUpgradeable.schedule, (fund.shares, 0, upgradeCall(), bytes32(0), SALT, MIN_DELAY)
        );
    }

    /// @notice Sent by anyone to `fund.admin` once `MIN_DELAY` has passed: `EXECUTOR_ROLE` is held by `address(0)`.
    function executeCall(Fund memory fund) internal pure returns (bytes memory) {
        return abi.encodeCall(TimelockControllerUpgradeable.execute, (fund.shares, 0, upgradeCall(), bytes32(0), SALT));
    }

    /// @notice `TimelockController.hashOperation` for the upgrade, to look up its state or cancel it.
    function operationId(Fund memory fund) internal pure returns (bytes32) {
        return keccak256(abi.encode(fund.shares, uint256(0), upgradeCall(), bytes32(0), SALT));
    }
}
