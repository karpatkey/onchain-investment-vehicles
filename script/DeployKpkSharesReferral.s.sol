// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {console} from "forge-std/Script.sol";
import {OivChainDeploy} from "./base/OivChainDeploy.sol";
import {KpkSharesReferral} from "../src/KpkSharesReferral.sol";

/// @title  DeployKpkSharesReferral
/// @notice Deploys the `KpkSharesReferral` mastercopy at its canonical CREATE2 address, the same on every chain that
///         has the canonical CREATE2 deployer `0x4e59…956C` (the script reverts where it is missing).
///         Funds opt into referral codes by having their admin call `upgradeToAndCall(<this address>, "")`.
///
/// @dev    An upgrade target only, never a factory input: `KpkOivFactory` keeps the `KpkShares` mastercopy it was
///         constructed with, and neither this salt nor `KpkSharesReferral`'s init code enters any other contract's
///         init code, so this script moves no salt-v4 address. Deploys nothing else. Idempotent: skips if the
///         address already has code (CREATE2 ties that code to this init code).
///
///         Run from a clean `git clone --recurse-submodules` (see docs/DEPLOYED_ADDRESSES.md): a drifted tree
///         compiles different metadata and lands at a different address than the documented one.
///
///         HyperEVM: the ~23 KB runtime costs ~4.6M gas of code deposit alone, over the ~3M small-block cap. Enable
///         big blocks for the deployer first (`usingBigBlocks` L1 action) and disable them after the receipt, as for
///         the salt-v4 kit.
///
/// Usage (per chain):
///   source .env && forge script script/DeployKpkSharesReferral.s.sol:DeployKpkSharesReferral \
///     --rpc-url <chain> --private-key $PRIVATE_KEY --broadcast
///   Then read the receipt and the runtime codehash at the address: the script's checks run in simulation.
contract DeployKpkSharesReferral is OivChainDeploy {
    bytes32 public constant SALT_SHARES_REFERRAL_MASTERCOPY =
        keccak256(abi.encodePacked("KpkSharesReferralMastercopy", uint256(1)));

    /// @notice The documented address (docs/DEPLOYED_ADDRESSES.md). `run()` refuses to deploy anywhere else, so a
    ///         drifted checkout fails here instead of landing a mastercopy at an undocumented address.
    ///         `test/ReferralMastercopySync.t.sol` asserts the prediction still matches it.
    address public constant EXPECTED_REFERRAL_MASTERCOPY = 0xc130bE3d9B02e56f05CFC4127B0D4d161f7cdfbA;

    function predictReferralMastercopy() public pure returns (address) {
        return _create2Address(SALT_SHARES_REFERRAL_MASTERCOPY, type(KpkSharesReferral).creationCode);
    }

    function run() external {
        address mastercopy = predictReferralMastercopy();
        require(
            mastercopy == EXPECTED_REFERRAL_MASTERCOPY,
            "predicted address differs from EXPECTED_REFERRAL_MASTERCOPY - build from a clean clone"
        );
        console.log("Chain id:                          ", block.chainid);
        console.log("Predicted KpkSharesReferral mastercopy:", mastercopy);

        if (mastercopy.code.length != 0) {
            console.log("[SKIP] KpkSharesReferral mastercopy already at:", mastercopy);
            return;
        }

        vm.startBroadcast();
        (bool ok,) = CANONICAL_CREATE2_DEPLOYER.call(
            abi.encodePacked(SALT_SHARES_REFERRAL_MASTERCOPY, type(KpkSharesReferral).creationCode)
        );
        vm.stopBroadcast();

        require(ok, "KpkSharesReferral mastercopy CREATE2 deploy failed");
        require(mastercopy.code.length != 0, "KpkSharesReferral mastercopy missing at predicted address");
        require(KpkSharesReferral(mastercopy).referralVersion() == 1, "KpkSharesReferral mastercopy probe failed");
        console.log("[OK]   KpkSharesReferral mastercopy deployed at:", mastercopy);
    }
}
