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
import {ReferralUpgradeBatches} from "script/ReferralUpgradeBatches.s.sol";
import {ReferralUpgrade} from "script/base/ReferralUpgrade.sol";

/// @title  ReferralUpgradeForkTest
/// @notice Upgrades live funds to the `KpkSharesReferral` mastercopy on a fork of their chain, through their real
///         admins, then runs a referral subscription through to approval:
///         - registry vs chain: the recorded admin holds `DEFAULT_ADMIN_ROLE`; a timelock has `MIN_DELAY`, the OIV Safe
///           as proposer and an open executor; a fund not yet upgraded does not support referrals;
///         - the upgrade keeps name, symbol, supply, request counter, the last request and the approved assets;
///         - after it, `referralVersion() == 1` and a referral request is created, tagged and approved.
///         Two entry points: every fund in `ReferralUpgrade.funds()` with registry-built calldata, and every committed
///         batch directory `script/safe-txs/referral-upgrade-*` with the calldata exactly as written in its files.
/// @dev    Fork tests at the latest block: each needs its chain's RPC (`MAINNET_URL`, `RH_URL`, `HYPEREVM_URL`) and
///         skips without it. They follow the real rollout instead of pinning a block. Per fund, steps already taken
///         on-chain (mastercopy deployed, upgrade scheduled, fund upgraded) are not replayed, and the end state is
///         asserted either way, so a schedule or execution in progress, including a batch executed only for some of
///         its funds, does not turn them red.
contract ReferralUpgradeForkTest is Test {
    using stdJson for string;

    bytes32 internal constant ERC1967_IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant CODE = bytes32("fork-test");
    string internal constant BATCHES_ROOT = "script/safe-txs";
    string internal constant BATCH_PREFIX = "referral-upgrade-";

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

    /// @notice Each committed batch directory holds exactly the files its manifest lists, named as the generator
    ///         names them, and its manifest agrees with the registry. Not a fork test: runs everywhere.
    function test_committedBatchDirectoriesMatchTheirManifests() public {
        uint256 dirs = _forEachBatchDir(0, false);
        assertGt(dirs, 0, "no referral-upgrade-* batch directory");
        // The pilot is the reviewed record of what was signed: it stays committed after execution.
        assertTrue(vm.isDir(string.concat(BATCHES_ROOT, "/referral-upgrade-usd-alpha")), "pilot batch missing");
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

    // ── Every committed batch, exactly as written ───────────────────────────────────────────────

    function test_ethereumBatchesUpgradeTheirFunds() public {
        _executeBatchesOn(1);
    }

    function test_robinhoodBatchesUpgradeTheirFunds() public {
        _executeBatchesOn(4663);
    }

    function test_hyperevmBatchesUpgradeTheirFunds() public {
        _executeBatchesOn(999);
    }

    // ── Drivers ─────────────────────────────────────────────────────────────────────────────────

    function _upgradeAllOn(uint256 chainId) internal {
        if (!_fork(chainId)) return;
        new DeployKpkSharesReferral().run();
        ReferralUpgrade.Fund[] memory f = ReferralUpgrade.funds();
        uint256 n;
        for (uint256 i = 0; i < f.length; i++) {
            if (f[i].chainId != chainId) continue;
            bytes memory first = f[i].timelocked ? ReferralUpgrade.scheduleCall(f[i]) : ReferralUpgrade.upgradeCall();
            _upgradeAndExercise(f[i], first, ReferralUpgrade.executeCall(f[i]));
            n++;
        }
        assertGt(n, 0, "no fund on this chain");
    }

    function _executeBatchesOn(uint256 chainId) internal {
        if (!_fork(chainId)) return;
        new DeployKpkSharesReferral().run();
        _forEachBatchDir(chainId, true);
    }

    /// @dev Visits every `referral-upgrade-*` directory: checks its files against its manifest and the registry, and,
    ///      when `execute`, upgrades each of its funds on `chainId` through the batch's own calldata.
    function _forEachBatchDir(uint256 chainId, bool execute) internal returns (uint256 visited) {
        Vm.DirEntry[] memory entries = vm.readDir(BATCHES_ROOT);
        for (uint256 d = 0; d < entries.length; d++) {
            if (!entries[d].isDir || !vm.contains(entries[d].path, string.concat("/", BATCH_PREFIX))) continue;
            string memory manifest = vm.readFile(string.concat(entries[d].path, "/manifest.json"));
            if (execute && manifest.readUint(".chainId") != chainId) continue;
            (ReferralUpgrade.Fund[] memory group, bytes[] memory first, bytes[] memory second) =
                _checkBatchDir(entries[d].path, manifest);
            if (execute) {
                for (uint256 i = 0; i < group.length; i++) {
                    _upgradeAndExercise(group[i], first[i], second[i]);
                }
            }
            visited++;
        }
    }

    /// @dev Registry check, upgrade (skipping what the real rollout already did), state kept, referral lifecycle.
    ///      `first` is `schedule` for a timelocked fund and `upgradeToAndCall` for a Safe-administered one; `second`
    ///      is `execute` (ignored for a Safe-administered fund).
    function _upgradeAndExercise(ReferralUpgrade.Fund memory fund, bytes memory first, bytes memory second) internal {
        _assertRegistry(fund);
        Snapshot memory before = _snapshot(fund);
        _upgradeViaAdmin(fund, first, second);
        _assertUpgraded(fund, before);
        _referralLifecycle(fund);
    }

    // ── Batch files ─────────────────────────────────────────────────────────────────────────────

    /// @dev Checks a batch directory and returns its funds with the calldata its files hold for each, in order.
    function _checkBatchDir(string memory dir, string memory manifest)
        internal
        returns (ReferralUpgrade.Fund[] memory group, bytes[] memory first, bytes[] memory second)
    {
        uint256 chainId = manifest.readUint(".chainId");
        assertEq(manifest.readAddress(".mastercopy"), ReferralUpgrade.mastercopy(), string.concat(dir, ": mastercopy"));
        assertEq(manifest.readBytes32(".salt"), ReferralUpgrade.SALT, string.concat(dir, ": salt"));
        assertEq(manifest.readUint(".minDelay"), ReferralUpgrade.MIN_DELAY, string.concat(dir, ": minDelay"));

        uint256 n;
        while (vm.keyExistsJson(manifest, string.concat(".funds[", vm.toString(n), "]"))) n++;
        assertGt(n, 0, string.concat(dir, ": no funds"));
        group = new ReferralUpgrade.Fund[](n);
        for (uint256 i = 0; i < n; i++) {
            string memory key = string.concat(".funds[", vm.toString(i), "]");
            group[i] = ReferralUpgrade.fundByName(manifest.readString(string.concat(key, ".name")));
            assertEq(group[i].chainId, chainId, string.concat(dir, ": fund on another chain"));
            assertEq(
                manifest.readAddress(string.concat(key, ".shares")), group[i].shares, string.concat(dir, ": shares")
            );
            assertEq(manifest.readAddress(string.concat(key, ".admin")), group[i].admin, string.concat(dir, ": admin"));
            assertEq(
                manifest.readBool(string.concat(key, ".timelocked")), group[i].timelocked, string.concat(dir, ": kind")
            );
            if (group[i].timelocked) {
                assertEq(
                    manifest.readBytes32(string.concat(key, ".operationId")),
                    ReferralUpgrade.operationId(group[i]),
                    string.concat(dir, ": operation id")
                );
                // Operators may send this straight to the timelock instead of using the execute batch.
                assertEq(
                    manifest.readBytes(string.concat(key, ".executeCalldata")),
                    ReferralUpgrade.executeCall(group[i]),
                    string.concat(dir, ": executeCalldata")
                );
            }
        }

        assertTrue(
            vm.keyExistsJson(manifest, ".generator"), string.concat(dir, ": not written by ReferralUpgradeBatches")
        );
        assertEq(
            manifest.readString(".generator"),
            new ReferralUpgradeBatches().GENERATOR(),
            string.concat(dir, ": not written by ReferralUpgradeBatches")
        );

        // Exactly the files the generator writes for this admin kind, and nothing else in the directory.
        string memory chain = new ReferralUpgradeBatches().chainName(chainId);
        string[] memory files = manifest.readStringArray(".files");
        string[] memory expected = new string[](group[0].timelocked ? 2 : 1);
        if (group[0].timelocked) {
            expected[0] = string.concat("1-schedule-", chain, ".json");
            expected[1] = string.concat("2-execute-", chain, ".json");
        } else {
            expected[0] = string.concat("1-upgrade-", chain, ".json");
        }
        assertEq(files.length, expected.length, string.concat(dir, ": manifest file count"));
        for (uint256 i = 0; i < files.length; i++) {
            assertEq(files[i], expected[i], string.concat(dir, ": manifest file name"));
        }
        assertEq(vm.readDir(dir).length, files.length + 1, string.concat(dir, ": files not listed in manifest.json"));

        if (group[0].timelocked) {
            first = _checkBatchFile(string.concat(dir, "/", files[0]), chainId, ReferralUpgrade.OIV_SAFE, group, 0);
            second = _checkBatchFile(string.concat(dir, "/", files[1]), chainId, ReferralUpgrade.OIV_SAFE, group, 1);
        } else {
            first = _checkBatchFile(string.concat(dir, "/", files[0]), chainId, group[0].admin, group, 2);
            second = new bytes[](n);
        }
    }

    /// @dev One Transaction Builder file: chain, Safe, and exactly one call per fund, each the call the registry builds
    ///      (`kind` 0 schedule, 1 execute, 2 direct upgrade), so a hand-edited file fails here. Returns the calldata.
    function _checkBatchFile(
        string memory path,
        uint256 chainId,
        address safe,
        ReferralUpgrade.Fund[] memory group,
        uint8 kind
    ) internal view returns (bytes[] memory data) {
        string memory batch = vm.readFile(path);
        assertEq(batch.readString(".chainId"), vm.toString(chainId), string.concat(path, ": chainId"));
        assertEq(batch.readAddress(".meta.createdFromSafeAddress"), safe, string.concat(path, ": Safe"));
        assertFalse(
            vm.keyExistsJson(batch, string.concat(".transactions[", vm.toString(group.length), "]")),
            string.concat(path, ": more calls than funds")
        );
        data = new bytes[](group.length);
        for (uint256 i = 0; i < group.length; i++) {
            string memory key = string.concat(".transactions[", vm.toString(i), "]");
            address to = kind == 2 ? group[i].shares : group[i].admin;
            bytes memory expected = kind == 0
                ? ReferralUpgrade.scheduleCall(group[i])
                : kind == 1 ? ReferralUpgrade.executeCall(group[i]) : ReferralUpgrade.upgradeCall();
            assertEq(batch.readAddress(string.concat(key, ".to")), to, string.concat(path, ": target"));
            assertEq(batch.readString(string.concat(key, ".value")), "0", string.concat(path, ": value"));
            data[i] = batch.readBytes(string.concat(key, ".data"));
            assertEq(data[i], expected, string.concat(path, ": calldata differs from ReferralUpgrade"));
        }
    }

    // ── Per-fund steps ──────────────────────────────────────────────────────────────────────────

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

    /// @dev Takes only the steps the real rollout has not: an upgraded fund is left alone, a scheduled operation is
    ///      executed rather than scheduled again (a cancelled one has no record left and is scheduled afresh).
    function _upgradeViaAdmin(ReferralUpgrade.Fund memory fund, bytes memory first, bytes memory second) internal {
        address impl = _implementation(fund);
        if (impl == ReferralUpgrade.mastercopy()) return;
        if (!fund.timelocked) {
            _send(fund.admin, fund.shares, first);
            return;
        }
        TimelockControllerUpgradeable timelock = TimelockControllerUpgradeable(payable(fund.admin));
        bytes32 op = ReferralUpgrade.operationId(fund);
        if (timelock.isOperationDone(op)) {
            revert(
                string.concat(
                    fund.name,
                    ": the referral upgrade was executed, but the implementation is now ",
                    vm.toString(impl),
                    ". It was changed after the upgrade (rollback or newer version); update ReferralUpgrade."
                )
            );
        }
        if (!timelock.isOperation(op)) _send(ReferralUpgrade.OIV_SAFE, fund.admin, first);
        uint256 t = block.timestamp;
        if (timelock.getTimestamp(op) > t) vm.warp(timelock.getTimestamp(op));
        _send(makeAddr("anyone"), fund.admin, second);
        assertTrue(timelock.isOperationDone(op), string.concat(fund.name, ": upgrade not executed"));
        vm.warp(t);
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
        IkpkShares.ApprovedAsset memory asset = _depositAsset(fund);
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

    function _depositAsset(ReferralUpgrade.Fund memory fund) internal view returns (IkpkShares.ApprovedAsset memory a) {
        KpkShares shares = KpkShares(fund.shares);
        address[] memory assets = shares.getApprovedAssets();
        for (uint256 i = 0; i < assets.length; i++) {
            a = shares.getApprovedAsset(assets[i]);
            if (a.canDeposit) return a;
        }
        revert(
            string.concat(
                fund.name, ": no asset accepts deposits, so referrals are moot here; drop the fund from ReferralUpgrade"
            )
        );
    }
}
