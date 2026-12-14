// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./kpkShares.TestBase.sol";
import {Options} from "openzeppelin-foundry-upgrades/Options.sol";
import {Upgrades} from "openzeppelin-foundry-upgrades/Upgrades.sol";
import {KpkSharesReferral} from "src/KpkSharesReferral.sol";

/// @notice Upgrade-safety tests for `KpkSharesReferral` as an upgrade target of `KpkShares`
/// @dev The OZ validations shell out to `@openzeppelin/upgrades-core` via npx (FFI; `ffi = true` in foundry.toml)
///      and read `out/build-info`. They need a build-info that contains each validated contract exactly once:
///      a clean or CI build produces one, but incremental rebuilds can leave several copies of `kpkShares.sol`
///      behind - if these tests fail with "Found multiple contracts", run `forge clean` first. The npx invocation
///      needs Node on PATH, which CI's ubuntu-latest runners have.
contract kpkSharesReferralUpgradeTest is kpkSharesTestBase {
    function setUp() public virtual override {
        super.setUp();
    }

    // ============================================================================
    // OZ Upgrade-Safety Validation
    // ============================================================================

    /// @notice `KpkSharesReferral` must be a valid upgrade of `KpkShares`: identical storage layout, and only the
    ///         findings its source annotates (`unsafe-allow-reachable delegatecall`, `unsafe-allow missing-initializer`).
    function testUpgradeOzValidatesReferralAgainstKpkShares() public {
        Options memory opts;
        opts.referenceContract = "kpkShares.sol:KpkShares";
        Upgrades.validateUpgrade("KpkSharesReferral.sol", opts);
    }

    // ============================================================================
    // Upgrade Migration
    // ============================================================================

    /// @notice A fund on the live `KpkShares` code (what the base setUp deploys) can upgrade to `KpkSharesReferral`
    ///         without losing anything: pending requests stay approvable, settled state stays intact, and the
    ///         referral flow works immediately afterwards. Only the admin can perform it.
    function testUpgradeToReferralKeepsPendingRequest() public {
        // Settled state: an approved (processed) subscription, settings, roles, an extra approved asset
        _testRequestProcessing(true, alice, _usdcAmount(100), SHARES_PRICE, true);
        vm.prank(admin);
        kpkSharesContract.setManagementFeeRate(150);
        Mock_ERC20 newAsset = new Mock_ERC20("NEW_ASSET", 18);
        vm.prank(ops);
        kpkSharesContract.updateAsset(address(newAsset), true, true, true);
        vm.prank(admin);
        kpkSharesContract.grantRole(OPERATOR, bob);

        // A pending subscription request from the plain path, escrowing bob's assets
        uint256 pendingAssets = _usdcAmount(500);
        uint256 minSharesOut = kpkSharesContract.assetsToShares(pendingAssets, SHARES_PRICE, address(usdc));
        vm.prank(bob);
        uint256 pendingId = kpkSharesContract.requestSubscription(pendingAssets, minSharesOut, address(usdc), bob);

        uint256 requestIdBefore = kpkSharesContract.requestId();
        uint256 bobSharesBefore = kpkSharesContract.balanceOf(bob);
        uint256 aliceSharesBefore = kpkSharesContract.balanceOf(alice);
        uint256 escrowBefore = kpkSharesContract.subscriptionAssets(address(usdc));

        // Non-admins cannot upgrade
        address referralImpl = address(new KpkSharesReferral()); // deployed before vm.expectRevert: a `new` expression is the next call
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IkpkShares.NotAuthorized.selector));
        kpkSharesContract.upgradeToAndCall(referralImpl, "");

        // The fund's admin upgrades to the referral implementation, the documented opt-in path
        vm.prank(admin);
        kpkSharesContract.upgradeToAndCall(referralImpl, "");
        KpkSharesReferral referral = KpkSharesReferral(address(kpkSharesContract));
        assertEq(referral.referralVersion(), 1, "proxy must be on the referral implementation");

        // Settled state intact
        assertEq(kpkSharesContract.requestId(), requestIdBefore, "requestId counter unchanged");
        assertEq(kpkSharesContract.balanceOf(alice), aliceSharesBefore, "settled shares unchanged");
        assertEq(kpkSharesContract.subscriptionAssets(address(usdc)), escrowBefore, "asset escrow unchanged");
        assertTrue(kpkSharesContract.hasRole(DEFAULT_ADMIN_ROLE, admin), "admin role preserved");
        assertTrue(kpkSharesContract.hasRole(OPERATOR, ops), "operator role preserved");
        assertTrue(kpkSharesContract.hasRole(OPERATOR, bob), "granted role preserved");
        assertTrue(kpkSharesContract.isApprovedAsset(address(usdc)), "USDC still approved");
        assertTrue(kpkSharesContract.isApprovedAsset(address(newAsset)), "extra approved asset preserved");
        assertEq(kpkSharesContract.managementFeeRate(), 150, "fee settings preserved");

        // The pending request is still approvable
        vm.prank(ops);
        uint256[] memory approveRequests = new uint256[](1);
        approveRequests[0] = pendingId;
        kpkSharesContract.processRequests(approveRequests, new uint256[](0), address(usdc), SHARES_PRICE);
        assertEq(
            uint8(kpkSharesContract.getRequest(pendingId).requestStatus),
            uint8(IkpkShares.RequestStatus.PROCESSED),
            "pre-upgrade pending request must be approvable after the upgrade"
        );
        assertGt(kpkSharesContract.balanceOf(bob), bobSharesBefore, "shares minted to the pending request's receiver");

        // The referral flow works right after the upgrade, continuing the request counter
        vm.prank(alice);
        uint256 referralId = referral.requestSubscriptionWithReferral(
            _usdcAmount(10), _sharesAmount(10), address(usdc), alice, bytes32("kpk")
        );
        assertEq(referralId, requestIdBefore + 1, "referral request continues the pre-upgrade counter");
        assertEq(
            uint8(kpkSharesContract.getRequest(referralId).requestStatus),
            uint8(IkpkShares.RequestStatus.PENDING),
            "referral request recorded as pending"
        );
    }
}
