# Subscription referral: implementation plan

Spec: `docs/specs/2026-12-14-subscription-referral-design.md`.

## Global Constraints

- **Do not edit** `src/kpkShares.sol`, `src/IkpkShares.sol`, or any file in the import graph of `KpkOivFactory`, `CcipOivDeployer`, `KpkTimelockDeployer` — comments included. Any edit moves the live salt-v4 addresses. `test/FactoryAddressSync.t.sol` and `test/DeployedKitSync.t.sol` must stay green with no constant changes.
- Do not change `foundry.toml` compiler settings (`solc_version`, `optimizer_runs`, `via_ir`, `bytecode_hash`); they also move live addresses.
- New interface `src/IkpkSharesReferral.sol`, exactly:
  ```solidity
  event SubscriptionReferral(uint256 indexed requestId, bytes32 indexed referralCode);
  function requestSubscriptionWithReferral(
      uint256 assetsIn, uint256 minSharesOut, address subscriptionAsset, address receiver,
      bytes32 referralCode
  ) external returns (uint256 requestId);
  function referralVersion() external pure returns (uint256); // returns 1
  ```
- New `src/KpkSharesReferral.sol`: `contract KpkSharesReferral is KpkShares, IkpkSharesReferral`. `requestSubscriptionWithReferral` = `Address.functionDelegateCall(address(this), abi.encodeCall(KpkShares.requestSubscription, (...)))`, decode the `uint256` id, then `emit SubscriptionReferral(id, referralCode)` unconditionally. Annotated `/// @custom:oz-upgrades-unsafe-allow delegatecall`. No new state variables. No code validation.
- Referral mastercopy salt: `keccak256(abi.encodePacked("KpkSharesReferralMastercopy", uint256(1)))`, deployed via `CANONICAL_CREATE2_DEPLOYER` (`script/base/OivChainDeploy.sol:27`). Never part of the factory's or orchestrator's init code.
- Project checks: `forge fmt --check`, `forge build --sizes`, `forge test` (CI: `.github/workflows/test.yml:42-48`).

## Out of Scope

- Redemption referrals; fee calculation and payout.
- New factory / orchestrator / timelock kit generation.
- Other repos (kpk-app, permissions-sdk, tokenized-fund backend): Rollout only.
- Mainnet deployment and fund upgrades (operational).

## Task 0: Environment

`lib/*` submodules are not initialized in this checkout (`git submodule status` shows `-` for all four). Run `git submodule update --init --recursive`, then `forge build` and `forge test` on the untouched tree to record the baseline: which tests pass, and `KpkShares` runtime size from `forge build --sizes`. Note fork tests that need RPC env vars (`.env.sample`).

Then a size spike: add `src/IkpkSharesReferral.sol` and `src/KpkSharesReferral.sol` with their final bodies (no tests yet) and run `forge build --sizes`. `.github/copilot-instructions.md:26-30` treats EIP-170 as a live budget. If `KpkSharesReferral` runtime exceeds 24,576 bytes, first slim the wrapper: drop the OZ `Address` import and bubble revert data with a few lines of assembly. If still over, stop and bring the user the measured numbers with the next lever: compile `KpkSharesReferral` alone under a lower `optimizer_runs` via Foundry `additional_compiler_profiles` + `compilation_restrictions`, verified to leave `FactoryAddressSync`/`DeployedKitSync` green. Copying the `requestSubscription` body into the subclass is not a fallback: the state it writes is `private` to `KpkShares`.

Acceptance: baseline and spike sizes recorded in the PR description; `FactoryAddressSync` green on the untouched tree (if red, the tree has drifted: follow `docs/DEPLOYED_ADDRESSES.md`'s fresh-clone guidance before going on).

## Task 1: Contract and unit tests

Files: `src/IkpkSharesReferral.sol` and `src/KpkSharesReferral.sol` (from the Task 0 spike), new `test/kpkShares.Referral.sol`.

Test setup, with zero edits to existing test files: `contract kpkSharesReferralTest is kpkSharesTestBase` overrides `setUp()` (virtual, `test/kpkShares.TestBase.sol:101`), calls `super.setUp()`, then as `admin` calls `upgradeToAndCall(address(new KpkSharesReferral()), "")` on `kpkSharesContract` (same pattern as `test/kpkShares.Upgrade.sol:33-40`). The base hardcodes `new KpkShares()` (`:103`), so this is the seam; it also exercises the real migration path.

1. Finalize NatSpec on both files.
2. Tests:
   - Referral call produces the same `UserRequest` (incl. `investor == caller`), `subscriptionAssets`, token balances and `requestId` increment as an equivalent plain call.
   - Tokens are pulled from the caller, not the fund (delegatecall preserves `msg.sender`).
   - Events in order: `SubscriptionRequest`, then `SubscriptionReferral(id, code)`; zero code still emits.
   - Plain `requestSubscription` on the referral implementation emits no `SubscriptionReferral` (`vm.recordLogs`).
   - Reverts bubble with the same custom error as the plain path (unapproved asset, invalid params, insufficient allowance).
   - `referralVersion()` returns 1 on a referral proxy and reverts on a plain `KpkShares` proxy.
   - A referral request is approved by `processRequests` and cancellable like any other.

Acceptance: `forge fmt --check` clean; `forge test --match-path test/kpkShares.Referral.sol` green; existing test files unmodified and green; `forge build --sizes` before/after numbers in the PR.

## Task 2: Upgrade safety

Files: new `test/kpkShares.ReferralUpgrade.sol`; `.github/workflows/test.yml` only if Node is missing for OZ validation.

1. Toolchain smoke test first: `Upgrades.validateUpgrade` of `kpkShares.sol:KpkShares` against itself as reference. Every existing test uses `UnsafeUpgrades`, so the `npx @openzeppelin/upgrades-core` FFI path (and its support for solc 0.8.34 output) has never run here. If it cannot run, use the fallback for step 3: a test or CI step diffing `forge inspect KpkShares storageLayout` against `forge inspect KpkSharesReferral storageLayout` (must be identical). Record which one is used.
2. Upgrade test: proxy on `new KpkShares()` (in-tree source = live code) with a pending subscription and settled state → `upgradeToAndCall(new KpkSharesReferral(), "")` by admin → pending request approves, balances/roles/assets intact, `requestSubscriptionWithReferral` works afterwards. Non-admin upgrade reverts.
3. Layout: `Upgrades.validateUpgrade("KpkSharesReferral.sol", opts)` with `opts.referenceContract = "kpkShares.sol:KpkShares"` must pass (only the annotated delegatecall allowed), or the step-1 fallback.
4. Test names contain capital-U `Upgrade` (e.g. `testUpgradeToReferralKeepsPendingRequest`); existing `testUpgrade*` names already run under `no_match_test = "upgrade"` (`foundry.toml:27`). Confirm with `forge test --list | grep ReferralUpgrade`.

Acceptance: both tests pass and appear in `forge test --list`; CI runs them (Node present or added).

## Task 3: Deterministic deploy and address pin

Files: new `script/DeployKpkSharesReferral.s.sol`, new `test/ReferralMastercopySync.t.sol`, `docs/DEPLOYED_ADDRESSES.md`.

1. Script: computes the CREATE2 address from the salt and `type(KpkSharesReferral).creationCode` (reuse `_create2Address` / `CANONICAL_CREATE2_DEPLOYER` by inheriting or importing `OivChainDeploy`, without editing it), skips if code exists, else deploys via the canonical deployer and asserts code at the predicted address. Logs the address. Deploys nothing else.
2. Sync test: pins `DOCUMENTED_REFERRAL_MASTERCOPY` against the prediction, same pattern and failure message style as `test/FactoryAddressSync.t.sol:77-84`.
3. Derive the address in a fresh `git clone --recurse-submodules` with `forge clean`; add a "KpkShares referral mastercopy" section to `docs/DEPLOYED_ADDRESSES.md` stating it is an upgrade target, not a factory input.

Acceptance: sync test green in a fresh clone; `FactoryAddressSync` and `DeployedKitSync` unchanged and green; script dry-run (`forge script ... ` without `--broadcast`) against a fork logs the documented address.

## Task 4: Docs

Files: `docs/KpkShares.md`, `README.md` if it lists the external API.

- Document `KpkSharesReferral`: `requestSubscriptionWithReferral` (permissions table `docs/KpkShares.md:76`, flow table `:162`), `SubscriptionReferral`, the `referralVersion()` probe, `bytes32` encoding (`stringToHex(code, { size: 32 })`), and that funds opt in by upgrade.

Acceptance: docs match the code; no claim that all funds support referrals.

## Rollout (outside this repo, in order)

1. Review of the new files against the deployed commit.
2. Deploy the referral mastercopy on chains with funds to upgrade, from the same fresh clone the documented address was derived in. Read back each chain's runtime codehash and record it in the `docs/DEPLOYED_ADDRESSES.md` section (as the salt-v4 table does), and add a fork assertion of address + codehash in the style of `test/DeployedKitSync.t.sol:46-67`; the in-tree sync test compares two values computed from the same source and cannot catch drift.
3. Tokenized-fund backend: add `IkpkSharesReferral` to its ABI if it should ingest referrals (it ignores unknown events, so this is not a safety gate).
4. Per selected fund: inventory admin (Safe or `TimelockController`, delay), fork-test the upgrade on the real proxy, schedule/execute `upgradeToAndCall`.
5. permissions-sdk: permit the new selector with `requestSubscription`'s constraints. kpk-app: `?ref=` capture (last-touch, 30 days), probe `referralVersion()`, call the new function when supported.
6. Payout: log query joining `SubscriptionReferral` to `SubscriptionApproval` on `(fund, requestId)`.

## Order

Task 0 → 1 → 2 → 3 → 4. Commit after each task.
