// SPDX-License-Identifier: MIT
pragma solidity ^0.8;

import {KpkShares} from "./kpkShares.sol";
import {IkpkSharesReferral} from "./IkpkSharesReferral.sol";

/// @title KpkSharesReferral - KpkShares with referral-tagged subscriptions
/// @author kpk
/// @notice Upgrade target for funds that opt into referral codes. Adds functions only: no state, so the storage
///         layout is exactly `KpkShares`'.
/// @dev A subclass in its own file, rather than an edit to `kpkShares.sol`, because `kpkShares.sol` is in the import
///      graph of the deployed `KpkOivFactory` and `CcipOivDeployer`: any edit to it, comments included, moves their
///      CREATE2 addresses. Nothing deployed imports this file. No initializer of its own, hence the annotation below:
///      there is no new state, and proxies upgrading to it are already initialized as `KpkShares`.
/// @custom:oz-upgrades-unsafe-allow missing-initializer
contract KpkSharesReferral is KpkShares, IkpkSharesReferral {
    /// @inheritdoc IkpkSharesReferral
    /// @dev Delegatecalls `requestSubscription` on `address(this)` (the proxy), the OZ `Multicall` construction:
    ///      same storage, same `msg.sender`, so tokens are pulled from and the request is recorded for the real
    ///      caller. A direct call is impossible: `requestSubscription` is external and not virtual, and the state it
    ///      writes is private to `KpkShares`. Called on the mastercopy itself, the inner call reverts on its empty,
    ///      initializer-disabled storage (no approved assets).
    ///      Revert data is re-thrown byte for byte, empty included: OZ `Address.functionDelegateCall` would turn an
    ///      empty revert (e.g. USDT's `transferFrom`) into `FailedCall()`, unlike the plain path.
    /// @custom:oz-upgrades-unsafe-allow-reachable delegatecall
    function requestSubscriptionWithReferral(
        uint256 assetsIn,
        uint256 minSharesOut,
        address subscriptionAsset,
        address receiver,
        bytes32 referralCode
    ) external returns (uint256 id) {
        (bool ok, bytes memory ret) = address(this)
            .delegatecall(
                abi.encodeCall(KpkShares.requestSubscription, (assetsIn, minSharesOut, subscriptionAsset, receiver))
            );
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        id = abi.decode(ret, (uint256));
        emit SubscriptionReferral(id, referralCode);
    }

    /// @inheritdoc IkpkSharesReferral
    function referralVersion() external pure returns (uint256) {
        return 1;
    }
}
