// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./kpkShares.TestBase.sol";
import {KpkSharesReferral} from "src/KpkSharesReferral.sol";

/// @notice Upgrade-safety tests for `KpkSharesReferral` as an upgrade target of `KpkShares`
contract kpkSharesReferralUpgradeTest is kpkSharesTestBase {
    string internal constant KPK_SHARES_ARTIFACT = "out/kpkShares.sol/KpkShares.json";
    string internal constant REFERRAL_ARTIFACT = "out/KpkSharesReferral.sol/KpkSharesReferral.json";

    /// @dev One `storageLayout.storage` entry. Forge ABI-encodes JSON objects with keys in alphabetical order
    ///      (astId, contract, label, offset, slot, type), so field ORDER must stay as is; names are free.
    struct StorageEntry {
        uint256 astId;
        string layoutOf;
        string label;
        uint256 offset;
        string slot;
        string typeId;
    }

    function setUp() public virtual override {
        super.setUp();
    }

    // ============================================================================
    // Storage Layout
    // ============================================================================

    /// @notice `KpkSharesReferral` must declare no state: its storage layout is `KpkShares`' entry for entry.
    /// @dev Reads the compiler's `storageLayout` output (`extra_output` in foundry.toml). OZ `Upgrades.validateUpgrade`
    ///      was rejected for this: it aborts with "Found multiple contracts" whenever an incremental build leaves more
    ///      than one build-info, so it only passes after `forge clean`. The OZ parents use ERC-7201 namespaced storage
    ///      and do not appear here; their source is shared and unchanged. Types are not compared: struct type ids
    ///      embed AST ids, which can differ between builds; label, slot and offset suffice.
    function testUpgradeReferralStorageLayoutMatchesKpkShares() public view {
        StorageEntry[] memory baseLayout = _storageLayout(KPK_SHARES_ARTIFACT);
        StorageEntry[] memory layout = _storageLayout(REFERRAL_ARTIFACT);

        assertGt(baseLayout.length, 0, "KpkShares storage layout missing from the artifact");
        assertEq(layout.length, baseLayout.length, "KpkSharesReferral must add no state variables");
        for (uint256 i = 0; i < layout.length; i++) {
            assertEq(layout[i].label, baseLayout[i].label, "storage label differs");
            assertEq(layout[i].slot, baseLayout[i].slot, "storage slot differs");
            assertEq(layout[i].offset, baseLayout[i].offset, "storage offset differs");
        }
    }

    function _storageLayout(string memory artifact) internal view returns (StorageEntry[] memory) {
        return abi.decode(vm.parseJson(vm.readFile(artifact), ".storageLayout.storage"), (StorageEntry[]));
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
