// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Script, console} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {ReferralUpgrade} from "./base/ReferralUpgrade.sol";

/// @title  ReferralUpgradeBatches
/// @notice Writes the Safe Transaction Builder batches that upgrade a set of live funds to the `KpkSharesReferral`
///         mastercopy, into `script/safe-txs/<OUT>/`. Pure file generation: reads no chain state, sends nothing.
///
///         Timelocked funds (Ethereum, Robinhood) get two files, both on the OIV Safe:
///         - `1-schedule-<chain>.json`: one `schedule` per fund timelock, `MIN_DELAY` (3 days).
///         - `2-execute-<chain>.json`: the matching `execute` calls, valid once the delay has passed. `EXECUTOR_ROLE`
///           is open, so any account can send the same calldata instead (see `manifest.json`).
///         Safe-administered funds (HYPE Split) get one `1-upgrade-<chain>.json` from the admin Safe itself.
///
///         All funds in one run must share a chain and an admin kind. `test/ReferralUpgradeFork.t.sol` executes every
///         committed batch on a fork against the real admins.
///
///         `OUT` must be named `referral-upgrade-<slug>`. Regenerating into a previous output replaces it; any other
///         existing directory is refused, never cleared.
///
/// Usage:
///   FUNDS=USD-Alpha OUT=referral-upgrade-usd-alpha \
///     forge script script/ReferralUpgradeBatches.s.sol:ReferralUpgradeBatches
contract ReferralUpgradeBatches is Script {
    using stdJson for string;

    /// @notice Stamped into every manifest this script writes; only a directory carrying it is ever rewritten.
    string public constant GENERATOR = "ReferralUpgradeBatches";
    string public constant OUT_PREFIX = "referral-upgrade-";

    function run() external {
        string[] memory names = vm.envString("FUNDS", ",");
        string memory out = vm.envString("OUT");
        string[] memory segments = vm.split(out, "/");
        require(vm.indexOf(segments[segments.length - 1], OUT_PREFIX) == 0, "OUT must be named referral-upgrade-<slug>");
        string memory dir = string.concat("script/safe-txs/", out);
        require(names.length > 0, "FUNDS is empty");

        ReferralUpgrade.Fund[] memory group = new ReferralUpgrade.Fund[](names.length);
        for (uint256 i = 0; i < names.length; i++) {
            group[i] = ReferralUpgrade.fundByName(names[i]);
            require(group[i].chainId == group[0].chainId, "all FUNDS must be on one chain");
            require(group[i].timelocked == group[0].timelocked, "all FUNDS must share an admin kind");
            require(group[i].timelocked || group[i].admin == group[0].admin, "Safe-administered FUNDS need one Safe");
            // A repeated fund repeats its timelock operation; the second schedule reverts and takes the batch with it.
            for (uint256 j = 0; j < i; j++) {
                require(group[j].shares != group[i].shares, "duplicate fund in FUNDS");
            }
        }

        _clearPreviousOutput(dir);
        vm.createDir(dir, true);
        string memory chain = chainName(group[0].chainId);
        string[] memory files;
        if (group[0].timelocked) {
            files = new string[](2);
            files[0] = string.concat("1-schedule-", chain, ".json");
            files[1] = string.concat("2-execute-", chain, ".json");
            vm.writeFile(string.concat(dir, "/", files[0]), _batch(group, ReferralUpgrade.OIV_SAFE, true));
            vm.writeFile(string.concat(dir, "/", files[1]), _batch(group, ReferralUpgrade.OIV_SAFE, false));
        } else {
            files = new string[](1);
            files[0] = string.concat("1-upgrade-", chain, ".json");
            vm.writeFile(string.concat(dir, "/", files[0]), _batch(group, group[0].admin, false));
        }
        vm.writeFile(string.concat(dir, "/manifest.json"), _manifest(group, files));
        console.log("Wrote", dir);
    }

    /// @dev Removes this generator's previous output from `dir`: the files its manifest lists, then the manifest. A
    ///      directory without this generator's manifest must be empty, else the run reverts, so another tool's files
    ///      (e.g. a CCIP wiring batch, whose directory also holds a `manifest.json`) are never touched. Files the
    ///      manifest does not list stay, and `test/ReferralUpgradeFork.t.sol` fails on them.
    function _clearPreviousOutput(string memory dir) internal {
        if (!vm.exists(dir)) return;
        string memory manifestPath = string.concat(dir, "/manifest.json");
        if (!vm.exists(manifestPath)) {
            require(vm.readDir(dir).length == 0, "OUT exists and was not written by this generator");
            return;
        }
        string memory manifest = vm.readFile(manifestPath);
        require(
            vm.keyExistsJson(manifest, ".generator")
                && keccak256(bytes(manifest.readString(".generator"))) == keccak256(bytes(GENERATOR)),
            "OUT exists and was not written by this generator"
        );
        string[] memory files = manifest.readStringArray(".files");
        for (uint256 i = 0; i < files.length; i++) {
            string memory path = string.concat(dir, "/", files[i]);
            if (vm.exists(path)) vm.removeFile(path);
        }
        vm.removeFile(manifestPath);
    }

    function chainName(uint256 chainId) public pure returns (string memory) {
        if (chainId == 1) return "ethereum";
        if (chainId == 999) return "hyperevm";
        if (chainId == 4663) return "robinhood";
        revert("no chain name for this chain id");
    }

    /// @dev `schedule` true: OIV Safe -> timelock.schedule. Otherwise timelocked funds get timelock.execute and
    ///      Safe-administered funds get the direct `upgradeToAndCall` on the shares proxy.
    function _batch(ReferralUpgrade.Fund[] memory group, address safe, bool schedule)
        internal
        pure
        returns (string memory)
    {
        string memory txs;
        string memory fundList;
        for (uint256 i = 0; i < group.length; i++) {
            address to = group[i].timelocked ? group[i].admin : group[i].shares;
            bytes memory data = !group[i].timelocked
                ? ReferralUpgrade.upgradeCall()
                : schedule ? ReferralUpgrade.scheduleCall(group[i]) : ReferralUpgrade.executeCall(group[i]);
            txs = string.concat(
                txs,
                i == 0 ? "" : ",",
                '{"to":"',
                vm.toString(to),
                '","value":"0","data":"',
                vm.toString(data),
                '","contractMethod":null,"contractInputsValues":null}'
            );
            fundList =
                string.concat(fundList, i == 0 ? "" : ", ", group[i].name, " (", vm.toString(group[i].shares), ")");
        }

        string memory step = !group[0].timelocked
            ? "upgradeToAndCall(mastercopy, \\\"\\\") on each fund's shares proxy, from its admin Safe; takes effect at once"
            : schedule
                ? "schedule upgradeToAndCall(mastercopy, \\\"\\\") on each fund's timelock, 3-day delay"
                : "execute the scheduled upgrade on each fund's timelock, once the 3-day delay has passed (any account may execute)";
        return string.concat(
            '{"version":"1.0","chainId":"',
            vm.toString(group[0].chainId),
            '","createdAt":0,"meta":{"name":"Referral upgrade - ',
            schedule ? "schedule" : group[0].timelocked ? "execute" : "upgrade",
            '","description":"Upgrade to the KpkSharesReferral mastercopy ',
            vm.toString(ReferralUpgrade.mastercopy()),
            ": ",
            step,
            ". Funds: ",
            fundList,
            '. Generated by script/ReferralUpgradeBatches.s.sol; executed on a fork by test/ReferralUpgradeFork.t.sol.","txBuilderVersion":"1.16.5","createdFromSafeAddress":"',
            vm.toString(safe),
            '","createdFromOwnerAddress":""},"transactions":[',
            txs,
            "]}"
        );
    }

    function _manifest(ReferralUpgrade.Fund[] memory group, string[] memory files)
        internal
        pure
        returns (string memory)
    {
        string memory fundsJson;
        for (uint256 i = 0; i < group.length; i++) {
            fundsJson = string.concat(
                fundsJson,
                i == 0 ? "" : ",",
                '{"name":"',
                group[i].name,
                '","shares":"',
                vm.toString(group[i].shares),
                '","admin":"',
                vm.toString(group[i].admin),
                '","timelocked":',
                group[i].timelocked ? "true" : "false",
                group[i].timelocked
                    ? string.concat(
                        ',"operationId":"',
                        vm.toString(ReferralUpgrade.operationId(group[i])),
                        '","executeCalldata":"',
                        vm.toString(ReferralUpgrade.executeCall(group[i])),
                        '"'
                    )
                    : "",
                "}"
            );
        }
        string memory fileList;
        for (uint256 i = 0; i < files.length; i++) {
            fileList = string.concat(fileList, i == 0 ? "" : ",", '"', files[i], '"');
        }
        return string.concat(
            '{"generator":"',
            GENERATOR,
            '","chain":"',
            chainName(group[0].chainId),
            '","chainId":',
            vm.toString(group[0].chainId),
            ',"mastercopy":"',
            vm.toString(ReferralUpgrade.mastercopy()),
            '","salt":"',
            vm.toString(ReferralUpgrade.SALT),
            '","minDelay":',
            vm.toString(ReferralUpgrade.MIN_DELAY),
            ',"order":"',
            group[0].timelocked
                ? "Precondition: the mastercopy is deployed on this chain and its runtime codehash read back. Sign and execute 1-schedule; after minDelay seconds, execute 2-execute from the Safe or send each fund's executeCalldata to its admin (timelock) from any account. If the mastercopy address changes before execution, cancel each operationId (OIV Safe holds CANCELLER_ROLE)."
                : "Precondition: the mastercopy is deployed on this chain and its runtime codehash read back. Sign and execute 1-upgrade from the admin Safe.",
            '","files":[',
            fileList,
            '],"funds":[',
            fundsJson,
            "]}"
        );
    }
}
