// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {ReferralUpgradeBatches} from "script/ReferralUpgradeBatches.s.sol";
import {ReferralUpgrade} from "script/base/ReferralUpgrade.sol";

/// @notice `script/ReferralUpgradeBatches.s.sol` without an RPC: it refuses inputs that would produce a broken or
///         wrong-chain batch, and reproduces the committed pilot batch.
/// @dev    One test function: the script reads `FUNDS`/`OUT` from the process environment, which parallel test
///         functions would race on. Output goes under `out/` so a failed run leaves nothing in `script/`.
contract ReferralUpgradeBatchesTest is Test {
    using stdJson for string;

    string internal constant OUT = "../../out/referral-upgrade-batches-test";
    string internal constant OUT_PATH = "out/referral-upgrade-batches-test";
    string internal constant PILOT_DIR = "script/safe-txs/referral-upgrade-usd-alpha";

    function test_generatorGuardsAndOutput() public {
        ReferralUpgradeBatches script = new ReferralUpgradeBatches();
        vm.setEnv("OUT", OUT);

        // Ethereum + Robinhood in one batch would put Robinhood calls under Ethereum's chain id.
        vm.setEnv("FUNDS", "USD-Alpha,SPY");
        vm.expectRevert(bytes("all FUNDS must be on one chain"));
        script.run();

        // A repeated fund repeats its timelock operation, and the second schedule reverts the whole batch.
        vm.setEnv("FUNDS", "USD-Alpha,USD-Alpha");
        vm.expectRevert(bytes("duplicate fund in FUNDS"));
        script.run();

        vm.setEnv("FUNDS", "USD-Alfa");
        vm.expectRevert(bytes("ReferralUpgrade: unknown fund USD-Alfa"));
        script.run();

        // OUT must name a referral batch: another tool's directory is never a target.
        vm.setEnv("FUNDS", "USD-Alpha");
        vm.setEnv("OUT", "ccip-wire-arc");
        vm.expectRevert(bytes("OUT must be named referral-upgrade-<slug>"));
        script.run();
        assertTrue(vm.exists("script/safe-txs/ccip-wire-arc/manifest.json"), "ccip-wire-arc touched");

        // An existing directory with someone else's manifest, or any files and no manifest, is refused, not cleared.
        string memory foreign = "out/referral-upgrade-batches-test-foreign";
        vm.createDir(foreign, true);
        vm.writeFile(string.concat(foreign, "/manifest.json"), '{"chain":"arc","files":["keep.json"]}');
        vm.writeFile(string.concat(foreign, "/keep.json"), "{}");
        vm.setEnv("OUT", "../../out/referral-upgrade-batches-test-foreign");
        vm.expectRevert(bytes("OUT exists and was not written by this generator"));
        script.run();
        vm.removeFile(string.concat(foreign, "/manifest.json"));
        vm.expectRevert(bytes("OUT exists and was not written by this generator"));
        script.run();
        assertTrue(vm.exists(string.concat(foreign, "/keep.json")), "foreign file removed");
        vm.removeDir(foreign, true);
        vm.setEnv("OUT", OUT);

        // Timelocked fund: reproduces the committed pilot exactly (calldata, target, value, Safe, chain).
        vm.setEnv("FUNDS", "USD-Alpha");
        script.run();
        _assertSameBatch("1-schedule-ethereum.json");
        _assertSameBatch("2-execute-ethereum.json");
        string memory generated = vm.readFile(string.concat(OUT_PATH, "/manifest.json"));
        string memory committed = vm.readFile(string.concat(PILOT_DIR, "/manifest.json"));
        assertEq(
            generated.readBytes32(".funds[0].operationId"), committed.readBytes32(".funds[0].operationId"), "op id"
        );
        assertEq(
            generated.readBytes(".funds[0].executeCalldata"),
            ReferralUpgrade.executeCall(ReferralUpgrade.fundByName("USD-Alpha")),
            "manifest executeCalldata"
        );
        assertEq(generated.readString(".generator"), script.GENERATOR(), "manifest generator stamp");

        // Safe-administered fund: one direct upgrade, proposed from the fund's own Safe.
        ReferralUpgrade.Fund memory hype = ReferralUpgrade.fundByName("HYPE-Split");
        vm.setEnv("FUNDS", "HYPE-Split");
        script.run();
        // Regenerating into the same OUT replaces the previous output instead of leaving its files behind.
        assertFalse(vm.exists(string.concat(OUT_PATH, "/1-schedule-ethereum.json")), "stale schedule file left");
        assertFalse(vm.exists(string.concat(OUT_PATH, "/2-execute-ethereum.json")), "stale execute file left");
        string memory upgrade = vm.readFile(string.concat(OUT_PATH, "/1-upgrade-hyperevm.json"));
        assertEq(upgrade.readString(".chainId"), "999");
        assertEq(upgrade.readAddress(".meta.createdFromSafeAddress"), hype.admin, "HYPE batch Safe");
        assertEq(upgrade.readAddress(".transactions[0].to"), hype.shares, "HYPE batch target");
        assertEq(upgrade.readBytes(".transactions[0].data"), ReferralUpgrade.upgradeCall(), "HYPE batch calldata");

        vm.removeDir(OUT_PATH, true);
    }

    function _assertSameBatch(string memory file) internal view {
        string memory generated = vm.readFile(string.concat(OUT_PATH, "/", file));
        string memory committed = vm.readFile(string.concat(PILOT_DIR, "/", file));
        assertEq(generated.readString(".chainId"), committed.readString(".chainId"), string.concat(file, ": chainId"));
        assertEq(
            generated.readAddress(".meta.createdFromSafeAddress"),
            committed.readAddress(".meta.createdFromSafeAddress"),
            string.concat(file, ": Safe")
        );
        assertEq(
            generated.readAddress(".transactions[0].to"),
            committed.readAddress(".transactions[0].to"),
            string.concat(file, ": to")
        );
        assertEq(
            generated.readString(".transactions[0].value"),
            committed.readString(".transactions[0].value"),
            string.concat(file, ": value")
        );
        assertEq(
            generated.readBytes(".transactions[0].data"),
            committed.readBytes(".transactions[0].data"),
            string.concat(file, ": calldata")
        );
    }
}
