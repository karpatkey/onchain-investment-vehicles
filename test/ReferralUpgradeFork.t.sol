// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test, Vm} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {
    TimelockControllerUpgradeable
} from "@openzeppelin/contracts-upgradeable/governance/TimelockControllerUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KpkShares} from "src/kpkShares.sol";
import {IkpkShares} from "src/IkpkShares.sol";
import {IkpkSharesReferral} from "src/IkpkSharesReferral.sol";
import {DeployKpkSharesReferral} from "script/DeployKpkSharesReferral.s.sol";
import {ReferralUpgrade} from "script/base/ReferralUpgrade.sol";

/// @title  ReferralUpgradeForkTest
/// @notice Upgrades every live fund in `ReferralUpgrade.funds()` to the `KpkSharesReferral` mastercopy on a fork of its
///         chain, through its real admin, then runs a referral subscription through to approval:
///         - registry vs chain: the recorded admin holds `DEFAULT_ADMIN_ROLE`; a timelock has `MIN_DELAY`, the OIV Safe
///           as proposer and an open executor; a fund not yet upgraded does not support referrals;
///         - the upgrade keeps name, symbol, supply, request counter, the last request and the approved assets;
///         - after it, `referralVersion() == 1` and a referral request is created, tagged and approved.
///         The committed Safe batches under `script/safe-txs/referral-upgrade-*` are executed exactly as written.
/// @dev    Fork tests at the latest block: each needs its chain's RPC (`MAINNET_URL`, `RH_URL`, `HYPEREVM_URL`) and
///         skips without it. They follow the real rollout instead of pinning a block: steps already taken on-chain
///         (mastercopy deployed, upgrade scheduled, fund upgraded) are not replayed, and the end state is asserted
///         either way, so scheduling or executing the pilot does not turn them red.
contract ReferralUpgradeForkTest is Test {
    using stdJson for string;

    bytes32 internal constant ERC1967_IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant CODE = bytes32("fork-test");
    string internal constant PILOT_DIR = "script/safe-txs/referral-upgrade-usd-alpha";

    struct Snapshot {
        string name;
        string symbol;
        uint256 totalSupply;
        uint256 requestId;
        bytes32 lastRequest;
        bytes32 approvedAssets;
    }

    /// @notice The registry upgrades to the address the deploy script pins. Not a fork test: runs everywhere.
    function test_registryMastercopyIsTheDeployScriptPin() public {
        assertEq(ReferralUpgrade.mastercopy(), new DeployKpkSharesReferral().EXPECTED_REFERRAL_MASTERCOPY());
    }

    // ── Every live fund, through its admin ──────────────────────────────────────────────────────

    function test_ethereumFundsUpgradeThroughTheirAdmins() public {
        _upgradeAllOn(1);
    }

    function test_robinhoodFundsUpgradeThroughTheirAdmins() public {
        _upgradeAllOn(4663);
    }

    function test_hyperevmFundsUpgradeThroughTheirAdmins() public {
        _upgradeAllOn(999);
    }

    // ── The committed pilot batch ───────────────────────────────────────────────────────────────

    /// @notice The USD Alpha batches upgrade the real fund when executed exactly as committed: the schedule batch from
    ///         the OIV Safe, then, once the delay has passed, the execute batch from an unprivileged account. Steps the
    ///         real rollout has already taken are not replayed: the calldata checks always run, and the end state is
    ///         asserted either way.
    function test_pilotBatchUpgradesUsdAlpha() public {
        if (!_fork(1)) return;
        ReferralUpgrade.Fund memory fund = ReferralUpgrade.fundByName("USD-Alpha");
        _assertRegistry(fund);
        new DeployKpkSharesReferral().run();
        Snapshot memory before = _snapshot(fund);

        string memory manifest = vm.readFile(string.concat(PILOT_DIR, "/manifest.json"));
        assertEq(manifest.readAddress(".mastercopy"), ReferralUpgrade.mastercopy(), "manifest mastercopy");
        assertEq(manifest.readBytes32(".funds[0].operationId"), ReferralUpgrade.operationId(fund), "operation id");
        bytes memory schedule = _checkBatch(string.concat(PILOT_DIR, "/1-schedule-ethereum.json"), fund, true);
        bytes memory execute = _checkBatch(string.concat(PILOT_DIR, "/2-execute-ethereum.json"), fund, false);

        if (_implementation(fund) != ReferralUpgrade.mastercopy()) {
            TimelockControllerUpgradeable timelock = TimelockControllerUpgradeable(payable(fund.admin));
            bytes32 op = ReferralUpgrade.operationId(fund);
            if (!timelock.isOperation(op)) _send(ReferralUpgrade.OIV_SAFE, fund.admin, schedule);
            assertTrue(timelock.isOperationPending(op), "upgrade not scheduled");
            if (timelock.getTimestamp(op) > block.timestamp) vm.warp(timelock.getTimestamp(op));
            _send(makeAddr("anyone"), fund.admin, execute);
            assertTrue(timelock.isOperationDone(op), "upgrade not executed");
        }

        _assertUpgraded(fund, before);
        _referralLifecycle(fund);
    }

    // ── Helpers ─────────────────────────────────────────────────────────────────────────────────

    function _upgradeAllOn(uint256 chainId) internal {
        if (!_fork(chainId)) return;
        new DeployKpkSharesReferral().run();
        ReferralUpgrade.Fund[] memory f = ReferralUpgrade.funds();
        uint256 n;
        for (uint256 i = 0; i < f.length; i++) {
            if (f[i].chainId != chainId) continue;
            _assertRegistry(f[i]);
            Snapshot memory before = _snapshot(f[i]);
            _upgradeViaAdmin(f[i]);
            _assertUpgraded(f[i], before);
            _referralLifecycle(f[i]);
            n++;
        }
        assertGt(n, 0, "no fund on this chain");
    }

    function _fork(uint256 chainId) internal returns (bool) {
        string memory env = chainId == 1 ? "MAINNET_URL" : chainId == 4663 ? "RH_URL" : "HYPEREVM_URL";
        string memory url = vm.envOr(env, string(""));
        if (bytes(url).length == 0) {
            vm.skip(true);
            return false;
        }
        vm.createSelectFork(url);
        assertEq(block.chainid, chainId, string.concat(env, " points at the wrong chain"));
        return true;
    }

    function _assertRegistry(ReferralUpgrade.Fund memory fund) internal {
        KpkShares shares = KpkShares(fund.shares);
        assertTrue(shares.hasRole(shares.DEFAULT_ADMIN_ROLE(), fund.admin), string.concat(fund.name, ": admin"));
        if (fund.timelocked) {
            TimelockControllerUpgradeable timelock = TimelockControllerUpgradeable(payable(fund.admin));
            assertEq(timelock.getMinDelay(), ReferralUpgrade.MIN_DELAY, string.concat(fund.name, ": timelock delay"));
            assertTrue(
                timelock.hasRole(timelock.PROPOSER_ROLE(), ReferralUpgrade.OIV_SAFE),
                string.concat(fund.name, ": OIV Safe proposer")
            );
            assertTrue(
                timelock.hasRole(timelock.EXECUTOR_ROLE(), address(0)), string.concat(fund.name, ": open executor")
            );
        }
        if (_implementation(fund) != ReferralUpgrade.mastercopy()) {
            vm.expectRevert();
            IkpkSharesReferral(fund.shares).referralVersion();
        }
    }

    /// @dev Takes only the steps the real rollout has not: an upgraded fund is left alone, and a scheduled operation is
    ///      executed rather than scheduled again.
    function _upgradeViaAdmin(ReferralUpgrade.Fund memory fund) internal {
        if (_implementation(fund) == ReferralUpgrade.mastercopy()) return;
        if (!fund.timelocked) {
            _send(fund.admin, fund.shares, ReferralUpgrade.upgradeCall());
            return;
        }
        TimelockControllerUpgradeable timelock = TimelockControllerUpgradeable(payable(fund.admin));
        bytes32 op = ReferralUpgrade.operationId(fund);
        if (!timelock.isOperation(op)) _send(ReferralUpgrade.OIV_SAFE, fund.admin, ReferralUpgrade.scheduleCall(fund));
        uint256 t = block.timestamp;
        if (timelock.getTimestamp(op) > t) vm.warp(timelock.getTimestamp(op));
        _send(makeAddr("anyone"), fund.admin, ReferralUpgrade.executeCall(fund));
        vm.warp(t);
    }

    /// @dev Checks a committed Transaction Builder batch holds exactly the one call the registry builds for `fund`, so
    ///      a hand-edited file fails here, and returns its calldata.
    function _checkBatch(string memory path, ReferralUpgrade.Fund memory fund, bool schedule)
        internal
        view
        returns (bytes memory data)
    {
        string memory batch = vm.readFile(path);
        assertEq(batch.readString(".chainId"), vm.toString(fund.chainId), "batch chainId");
        assertEq(batch.readAddress(".meta.createdFromSafeAddress"), ReferralUpgrade.OIV_SAFE, "batch Safe");
        bytes memory expected = schedule ? ReferralUpgrade.scheduleCall(fund) : ReferralUpgrade.executeCall(fund);
        assertEq(batch.readAddress(".transactions[0].to"), fund.admin, "batch target");
        assertEq(batch.readString(".transactions[0].value"), "0", "batch value");
        data = batch.readBytes(".transactions[0].data");
        assertEq(data, expected, "batch calldata differs from ReferralUpgrade");
        assertFalse(vm.keyExistsJson(batch, ".transactions[1]"), "batch must hold exactly one call");
    }

    function _send(address from, address to, bytes memory data) internal {
        vm.prank(from);
        (bool ok, bytes memory ret) = to.call(data);
        assertTrue(ok, string(ret));
    }

    function _implementation(ReferralUpgrade.Fund memory fund) internal view returns (address) {
        return address(uint160(uint256(vm.load(fund.shares, ERC1967_IMPLEMENTATION_SLOT))));
    }

    function _snapshot(ReferralUpgrade.Fund memory fund) internal view returns (Snapshot memory s) {
        KpkShares shares = KpkShares(fund.shares);
        s.name = shares.name();
        s.symbol = shares.symbol();
        s.totalSupply = shares.totalSupply();
        s.requestId = shares.requestId();
        s.lastRequest = keccak256(abi.encode(shares.getRequest(s.requestId)));
        s.approvedAssets = keccak256(abi.encode(shares.getApprovedAssets()));
    }

    function _assertUpgraded(ReferralUpgrade.Fund memory fund, Snapshot memory before) internal view {
        KpkShares shares = KpkShares(fund.shares);
        assertEq(_implementation(fund), ReferralUpgrade.mastercopy(), string.concat(fund.name, ": implementation"));
        assertEq(IkpkSharesReferral(fund.shares).referralVersion(), 1, string.concat(fund.name, ": probe"));

        Snapshot memory afterUpgrade = _snapshot(fund);
        assertEq(afterUpgrade.name, before.name, string.concat(fund.name, ": name"));
        assertEq(afterUpgrade.symbol, before.symbol, string.concat(fund.name, ": symbol"));
        assertEq(afterUpgrade.totalSupply, before.totalSupply, string.concat(fund.name, ": supply"));
        assertEq(afterUpgrade.requestId, before.requestId, string.concat(fund.name, ": request counter"));
        assertEq(afterUpgrade.lastRequest, before.lastRequest, string.concat(fund.name, ": last request"));
        assertEq(afterUpgrade.approvedAssets, before.approvedAssets, string.concat(fund.name, ": approved assets"));
        assertTrue(shares.hasRole(shares.DEFAULT_ADMIN_ROLE(), fund.admin), string.concat(fund.name, ": admin kept"));
    }

    /// @dev Referral request -> `SubscriptionReferral` -> operator approval, on the upgraded live fund. The test grants
    ///      itself `OPERATOR` through the fund's admin, on the fork only.
    function _referralLifecycle(ReferralUpgrade.Fund memory fund) internal {
        KpkShares shares = KpkShares(fund.shares);
        IkpkShares.ApprovedAsset memory asset = _depositAsset(shares);
        uint256 amount = 100 * 10 ** asset.decimals;
        address investor = makeAddr(string.concat("investor-", fund.name));
        deal(asset.asset, investor, amount);
        vm.prank(investor);
        IERC20(asset.asset).approve(fund.shares, amount);

        uint256 expectedId = shares.requestId() + 1;
        vm.expectEmit(true, true, false, true, fund.shares);
        emit IkpkSharesReferral.SubscriptionReferral(expectedId, CODE);
        vm.prank(investor);
        uint256 id =
            IkpkSharesReferral(fund.shares).requestSubscriptionWithReferral(amount, 1, asset.asset, investor, CODE);
        assertEq(id, expectedId, string.concat(fund.name, ": request id"));
        assertEq(shares.getRequest(id).investor, investor, string.concat(fund.name, ": investor"));

        address operator = makeAddr("operator");
        bytes32 operatorRole = shares.OPERATOR();
        vm.prank(fund.admin);
        shares.grantRole(operatorRole, operator);
        uint256 price = shares.getLastSettledPrice(asset.asset);
        uint256[] memory approve = new uint256[](1);
        approve[0] = id;
        vm.prank(operator);
        shares.processRequests(approve, new uint256[](0), asset.asset, price == 0 ? 1e8 : price);
        assertEq(
            uint8(shares.getRequest(id).requestStatus),
            uint8(IkpkShares.RequestStatus.PROCESSED),
            string.concat(fund.name, ": approved")
        );
        assertGt(shares.balanceOf(investor), 0, string.concat(fund.name, ": shares minted"));
    }

    function _depositAsset(KpkShares shares) internal view returns (IkpkShares.ApprovedAsset memory a) {
        address[] memory assets = shares.getApprovedAssets();
        for (uint256 i = 0; i < assets.length; i++) {
            a = shares.getApprovedAsset(assets[i]);
            if (a.canDeposit) return a;
        }
        revert("fund has no deposit asset");
    }
}
