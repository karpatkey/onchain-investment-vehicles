// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeployKpkSharesReferral} from "script/DeployKpkSharesReferral.s.sol";

/// @notice Pins `DeployKpkSharesReferral.EXPECTED_REFERRAL_MASTERCOPY` (the address in docs/DEPLOYED_ADDRESSES.md) to
///         what the script actually deploys. The constant is read off a real script instance, not mirrored here.
/// @dev    Like the salt-v4 guards in `FactoryAddressSync.t.sol`, both sides are computed from the same source, so a
///         drifted working tree moves both together: re-derive only from a clean clone. Once deployed, a fork check
///         against chain state is what catches a deploy from a drifted tree.
contract ReferralMastercopySyncTest is Test {
    function test_documentedReferralMastercopyAddressMatchesDeployPath() public {
        DeployKpkSharesReferral script = new DeployKpkSharesReferral();
        assertEq(
            script.predictReferralMastercopy(),
            script.EXPECTED_REFERRAL_MASTERCOPY(),
            "KpkSharesReferral mastercopy prediction drifted from docs/DEPLOYED_ADDRESSES.md - re-derive from a clean clone"
        );
    }
}
