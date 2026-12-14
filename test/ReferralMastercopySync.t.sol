// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeployKpkSharesReferral} from "script/DeployKpkSharesReferral.s.sol";
import {KpkSharesReferral} from "src/KpkSharesReferral.sol";

/// @notice Guards `script/DeployKpkSharesReferral.s.sol`: its pinned `EXPECTED_REFERRAL_MASTERCOPY` (the address in
///         docs/DEPLOYED_ADDRESSES.md) must be what this tree's build deploys, and `run()` must land exactly there.
/// @dev    The pin is a literal, so any change to the `KpkSharesReferral` init code (source, compiler settings, or a
///         drifted tree) fails here until the literal and the docs are re-derived from a clean clone. It does not read
///         the Markdown. Once deployed, verify each chain's runtime codehash against the deployed address.
contract ReferralMastercopySyncTest is Test {
    DeployKpkSharesReferral internal script;

    function setUp() public {
        script = new DeployKpkSharesReferral();
    }

    function test_documentedReferralMastercopyAddressMatchesDeployPath() public view {
        assertEq(
            script.predictReferralMastercopy(),
            script.EXPECTED_REFERRAL_MASTERCOPY(),
            "KpkSharesReferral mastercopy prediction drifted from docs/DEPLOYED_ADDRESSES.md - re-derive from a clean clone"
        );
    }

    /// @notice `run()` deploys through the canonical CREATE2 deployer to the pinned address, and a second run skips.
    function test_runDeploysAtPinnedAddressThenSkips() public {
        address expected = script.EXPECTED_REFERRAL_MASTERCOPY();
        assertEq(expected.code.length, 0, "precondition: nothing at the pinned address");

        script.run();
        // The UUPS `__self` immutable embeds each instance's own address, so compare against a fresh build with its
        // address rewritten to the pinned one.
        address fresh = address(new KpkSharesReferral());
        string memory expectedRuntime = vm.replace(vm.toString(fresh.code), _hexAddress(fresh), _hexAddress(expected));
        assertEq(
            vm.toString(expected.code), expectedRuntime, "deployed runtime differs from this build's KpkSharesReferral"
        );
        assertEq(KpkSharesReferral(expected).referralVersion(), 1);

        bytes32 codehash = expected.codehash;
        script.run();
        assertEq(expected.codehash, codehash, "second run must leave the deployed code untouched");
    }

    function _hexAddress(address a) internal pure returns (string memory) {
        return vm.replace(vm.toLowercase(vm.toString(a)), "0x", "");
    }
}
