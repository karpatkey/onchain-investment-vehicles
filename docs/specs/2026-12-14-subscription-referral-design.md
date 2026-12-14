# Subscription referral code: design

Goal: a subscription request can carry a referral code that lands in an event of the same tx, so referral fees can be computed off-chain. Fee calculation and payout are out of scope. Redemptions are unchanged.

Constraint: purely additive. Nothing an existing caller, indexer, permission or deployment depends on may change, and nothing live may need redeploying.

## Why a subclass, not an edit to `kpkShares.sol`

`src/kpkShares.sol` is in the import graph of the live salt-v4 kit (`docs/DEPLOYED_ADDRESSES.md:15`, live on 21 chains):

- `KpkOivFactory` imports it (`src/KpkOivFactory.sol:8`), and the factory's constructor args include the shares mastercopy address predicted from `type(KpkShares).creationCode` (`script/base/OivChainDeploy.sol:130,149-151`). `CcipOivDeployer` imports the factory.
- Solidity metadata hashes source text into bytecode, so any edit to `kpkShares.sol`, comments included, moves the predicted mastercopy, factory and orchestrator addresses (`.github/copilot-instructions.md:12-19`). `test/FactoryAddressSync.t.sol` goes red, HEAD stops reproducing the live kit, and `script/deploy-chain.sh` on a new chain would deploy a second factory generation.

So `kpkShares.sol`, `IkpkShares.sol` and everything the factory or orchestrator imports stay byte-identical. The feature lives in new files that nothing deployed imports.

## Contract

New `src/IkpkSharesReferral.sol`:

```solidity
interface IkpkSharesReferral {
    /// @notice Emitted right after SubscriptionRequest by requestSubscriptionWithReferral.
    event SubscriptionReferral(uint256 indexed requestId, bytes32 indexed referralCode);

    /// @notice requestSubscription plus a referral code recorded in SubscriptionReferral.
    function requestSubscriptionWithReferral(
        uint256 assetsIn,
        uint256 minSharesOut,
        address subscriptionAsset,
        address receiver,
        bytes32 referralCode
    ) external returns (uint256 requestId);

    /// @notice Feature probe. Returns 1. Reverts on funds not upgraded (KpkShares has no fallback).
    function referralVersion() external pure returns (uint256);
}
```

New `src/KpkSharesReferral.sol`:

```solidity
contract KpkSharesReferral is KpkShares, IkpkSharesReferral {
    /// @custom:oz-upgrades-unsafe-allow-reachable delegatecall
    function requestSubscriptionWithReferral(...) external returns (uint256 id) {
        (bool ok, bytes memory ret) = address(this).delegatecall(
            abi.encodeCall(KpkShares.requestSubscription, (assetsIn, minSharesOut, subscriptionAsset, receiver))
        );
        if (!ok) {
            assembly ("memory-safe") { revert(add(ret, 0x20), mload(ret)) }
        }
        id = abi.decode(ret, (uint256));
        emit SubscriptionReferral(id, referralCode);
    }

    function referralVersion() external pure returns (uint256) { return 1; }
}
```

- **Self-delegatecall** (the OZ `Multicall` pattern): `address(this)` is the proxy, so the call re-enters the proxy, which delegates to the current implementation in the same storage context with `msg.sender` preserved. `requestSubscription` therefore pulls tokens from, and records as `investor`, the real caller. A raw `delegatecall` re-throws the inner revert data byte for byte, so errors are identical to the plain call, empty reverts included; OZ `Address.functionDelegateCall` was replaced because it turns an empty revert (e.g. USDT's `transferFrom`) into `FailedCall()`.
- **Why delegatecall is forced, not a style choice:** `requestSubscription` is `external` and not `virtual`, and the state it writes (`_requests`, `_pendingRequestsCount`, `_approvedAssetsMap`) is `private` (`src/kpkShares.sol:73,88,122`). A subclass can neither call the body internally nor copy it, since a copy cannot reach that storage without redeclaring it.
- **Why `referralVersion()`, not ERC-165:** `supportsInterface` is not `virtual` (`src/kpkShares.sol:599-606`), so the subclass cannot add an id. `KpkShares` has no fallback, so on an un-upgraded proxy `referralVersion()` reverts; frontends treat a revert as "unsupported".
- **Event emitted unconditionally**, zero code included: no branch; frontends only call the function when they have a code.
- **No new state.** Storage layout is `KpkShares`' exactly.

### Choices and why

| Choice | Reason |
|---|---|
| New function name, not an overload or changed signature | A changed signature removes the old selector; an overload forces signature disambiguation in some tooling. |
| Separate event, not a field on `SubscriptionRequest` | Changing the event is impossible without editing `kpkShares.sol`, and a new field would change topic0 for every indexer. |
| `bytes32` code | Fixed size, cheap, indexed for log filtering. Short codes encode via viem `stringToHex(code, { size: 32 })`. Code → payee mapping stays off-chain. |
| No storage | The event is the record; `(chainId, fund, requestId)` joins it to `SubscriptionApproval` / `Denial` / `Cancellation` / `RequestExpired`, so only approved subscriptions pay. Payout rules the contract cannot enforce (fund allowlist, net rather than gross volume, canonical codes, finality) are in `docs/KpkShares.md` § Referral Extension. |
| No on-chain code validation | The code is user-supplied either way; self-referral and unknown codes are filtered at payout. |
| Salt-v5 re-rollout with an edited `kpkShares.sol` (rejected) | Gives every new fund referrals and a proper ERC-165 id, at the cost of redeploying the factory, orchestrator and mastercopy kit on every chain. |
| Separate `ReferralRegistry` contract (rejected) | No upgrade, but EOAs need a second tx, so the code is not in the subscription tx. |
| Trailing-calldata tag on `requestSubscription` (rejected) | Invisible in the ABI, unencodable in Safe UI, Zodiac Roles acceptance unverified. |
| Deposit data (investor, receiver, asset, amounts) in `SubscriptionReferral` (rejected) | Subscriptions are async: the request tx carries requested amounts only, while settled assets and minted shares arrive later in `SubscriptionApproval` from the operator's `processRequests` tx, and a request may instead be denied, cancelled or expire. The payout join on `(fund, requestId)` is needed regardless, and the request-time fields would duplicate `SubscriptionRequest`, emitted just before in the same tx. Tagging `SubscriptionApproval` itself would need an edit to `kpkShares.sol`. |

## Backward compatibility

| Surface | Expected | Proof |
|---|---|---|
| Live kit (mastercopy, factory, orchestrator, timelock kit) | unchanged, reproducible from HEAD | `test/FactoryAddressSync.t.sol`, `test/DeployedKitSync.t.sol` green with no constant edits |
| `requestSubscription` selector and behavior | unchanged | inherited, source untouched; existing tests unmodified |
| Existing events, `UserRequest`, `IkpkShares` id | unchanged | source untouched |
| Storage layout | identical to `KpkShares` | `test/kpkShares.ReferralUpgrade.sol` compares the compiler's `storageLayout` artifacts entry for entry (count, label, slot, offset). In-tree `KpkShares` is the deployed bytecode (pinned by the sync tests), so it is a valid reference. OZ `validateUpgrade` passes too (after `forge clean`) but is not in the suite: it aborts on incremental builds with "Found multiple contracts". |
| Pending requests across the upgrade | processed normally | upgrade test: proxy on `new KpkShares()` (= live code) with pending request → upgrade to `KpkSharesReferral` → approve |
| Funds not upgraded | work as before | frontend probe reverts → plain `requestSubscription` |
| Existing Roles permissions | still valid | new selector is opt-in |
| Funds deployed by the factory later | get plain `KpkShares` | expected drift; upgrade them individually if they need referrals |

## Deployment

- New script deploys `KpkSharesReferral` through `CANONICAL_CREATE2_DEPLOYER` (`script/base/OivChainDeploy.sol:27`) with its own salt (`keccak256(abi.encodePacked("KpkSharesReferralMastercopy", uint256(1)))`), so it lands at one address on every chain. The salt and init code never enter the factory's or orchestrator's init code.
- A sync test pins the documented referral mastercopy address, same pattern as `test/FactoryAddressSync.t.sol`; `docs/DEPLOYED_ADDRESSES.md` gets a section for it. Re-derive from a fresh clone with `forge clean`, as that doc requires.
- Funds opt in by their admin calling `upgradeToAndCall(referralMastercopy, "")` (Safe, or `TimelockController` schedule → delay → execute).

## Risks and checks

- **Contract size.** Deployed `KpkShares` runtime is 22,681 B of the 24,576-byte EIP-170 limit (`via_ir`, `optimizer_runs = 2000`). The subclass adds a dispatch entry, an ABI encode/decode, inline revert bubbling and an event; measure with `forge build --sizes`. If a future change does not fit: with user sign-off, compile `KpkSharesReferral` alone under lower `optimizer_runs` (Foundry `additional_compiler_profiles` + `compilation_restrictions`), checked to leave the live-kit sync tests green.
- **OZ annotations.** `KpkSharesReferral` carries `unsafe-allow-reachable delegatecall` and `unsafe-allow missing-initializer` for OZ upgrade tooling; validated once with `validateUpgrade` against `kpkShares.sol:KpkShares` after `forge clean`, not run in CI.
- **Test filter.** `foundry.toml:27` sets `no_match_test = "upgrade"` (regex, likely case-sensitive). Name new tests with capital `Upgrade` and confirm with `forge test --list` that they run.
- **Audit.** The Oct 2025 reports predate code edited through Jan 2026. Review the new files against the deployed commit (`main@fe62dd4` per `docs/DEPLOYED_ADDRESSES.md`); the diff is two new contracts and touches no audited source.
- **Tokenized-fund backend.** It reads fund logs with viem `strict: true` and no event filter (`backend/src/worker/events-watcher.ts:69-90`, `backend/src/worker/index.ts:71,86`), over an HTTP transport (`backend/src/chains.ts:62-65`), so both catch-up (`getContractEvents`) and the tail (`watchContractEvent`, polling) decode through viem's log parser, which drops logs whose topic0 is not in the ABI regardless of `strict` (per review against viem 2.37.3; viem not read here). Upgraded funds therefore do not break it; it ignores `SubscriptionReferral` until its ABI includes it. A switch to a WebSocket transport would change this: viem's subscription path delivers unknown logs with no `eventName`. Whether earlier referral events backfill depends on the worker's checkpoint.

## Rollout order

1. Contract, tests, deploy script, docs merged.
2. Review of the new files.
3. Referral mastercopy deployed on chains with funds to upgrade, from the fresh clone the documented address was derived in; per-chain runtime codehash recorded and asserted by a fork test.
4. Backend ABI regenerated (from `KpkSharesReferral`) before or alongside the first upgrade if it should ingest referrals.
5. Selected funds upgraded; fork-test each against its real proxy first. Schedule a timelock upgrade only after the mastercopy exists and its codehash is read back; if the expected address changes after scheduling, cancel the old operation, since the executor role is open and anyone could deploy the superseded bytecode and execute it.
6. permissions-sdk: permit `requestSubscriptionWithReferral` with `requestSubscription`'s constraints for Safes that deposit through Roles. kpk-app: capture `?ref=<code>`, probe `referralVersion()`, call the new function when supported and a code is stored, else `requestSubscription`; show the code before signing.
7. Payout: log query joining `SubscriptionReferral` to `SubscriptionApproval` on `(chainId, fund, requestId)`, under the payout rules in `docs/KpkShares.md` § Referral Extension.

Each step is safe alone; stopping after any leaves everything working.

## Open decisions (defaults)

| # | Decision | Default |
|---|---|---|
| 1 | Which funds upgrade | Selected funds |
| 2 | Frontend attribution | Last-touch, 30-day expiry |
| 3 | Payout data source | Log query (Dune or script) until a backend table is needed |
