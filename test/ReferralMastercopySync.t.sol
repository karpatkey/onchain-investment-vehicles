// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeployKpkSharesReferral} from "script/DeployKpkSharesReferral.s.sol";

/// @notice Pins the documented `KpkSharesReferral` mastercopy address (docs/DEPLOYED_ADDRESSES.md) to what
///         `script/DeployKpkSharesReferral.s.sol` deploys, read off a real script instance.
/// @dev    Like the salt-v4 guards in `FactoryAddressSync.t.sol`, both sides are computed from the same source, so a
///         drifted working tree moves both together: re-derive only from a clean clone. Once deployed, a fork check
///         against chain state is what catches a deploy from a drifted tree.
contract ReferralMastercopySyncTest is Test {
    address internal constant DOCUMENTED_REFERRAL_MASTERCOPY = 0xCb2169714C5313160c8E1827A6510517DA1b9430;

    function test_documentedReferralMastercopyAddressMatchesDeployPath() public {
        assertEq(
            new DeployKpkSharesReferral().predictReferralMastercopy(),
            DOCUMENTED_REFERRAL_MASTERCOPY,
            "KpkSharesReferral mastercopy prediction drifted from docs/DEPLOYED_ADDRESSES.md - re-derive from a clean clone"
        );
    }
}
