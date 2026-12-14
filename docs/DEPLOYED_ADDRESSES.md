# KpkOivFactory — Production Deployment Addresses

Canonical addresses of the OIV infrastructure (`KpkOivFactory`, `CcipOivDeployer`, the shared `KpkShares` mastercopy and the timelock kit), deployed through the canonical CREATE2 deployer (`0x4e59b44847b379578588920cA78FbF26c0B4956C`). Each contract lands at the same address on every EVM chain by construction (same canonical deployer, same salt, same constructor args). Whether a given address is deployed yet is stated per section and per row below; do not read this line as a deployment claim.

> **This file records only the CURRENT infra, plus the older stack a live fund still runs on.**
> Deploy new funds exclusively through the **salt v4** addresses in the next section. The salt-v3
> stack below it is superseded and listed only because XAUt Carry and WBTC Carry run on it. The
> `0x0d94…d420` factory further down is the pre-patch **v2.1.0** build (the June-2026 ERC-1271
> bypass); it is listed **only** because the kUSD fund lives on it, never as a deploy target.
> The intermediate **salt-v1 and salt-v2** builds are unused by any fund and are therefore not
> recorded here at all — they remain on-chain, and git history has the detail if it is ever needed.

---

## Current — salt v4 (LIVE on 21 chains, Security Council-owned)

Deployed **2026-09-29** from `main@fe62dd4` (squash of #50 + #60), built in a fresh clone with forge
1.7.1 and solc 0.8.34. Salts are `uint256(4)`. Every contract is CREATE2-deployed through
`0x4e59b44847b379578588920cA78FbF26c0B4956C`, so each address is identical on every chain. Robinhood Chain
(chainId `4663`) was added as the 20th chain on **2026-10-06**, from a copy of the same frozen clone, and
Arc (chainId `5042`) as the 21st on **2026-11-10**, from `main@4df34d1` (#68) (see their per-chain notes
below).

| Contract | Salt-v4 address | Runtime codehash (identical on all 21) |
|---|---|---|
| `KpkOivFactory` | `0x73Bb12a05669748f3c9cbE8764271c69182f49E5` | `0x5b14bc7b7882da06e279e67f3e687d09dbe81cb0247c812d69d1ee9224ee72e2` |
| `CcipOivDeployer` (orchestrator) | `0xD99e4B13fc50A6321f6A84f2D4F83d6e34AE699D` | `0x15be0ec4f19b6e0ae36ffd5122a6a76aa4bab8baec95001a96a61fe13ab37b02` |
| `KpkShares` mastercopy (shared by every fund's proxy) | `0x729Fb58a61a6f8349657fBc9f17BA4D36C9e72fC` | `0x7e4ff4382a936b7918edbc8680c2ebe9feaec86456fe80eb19ec694934cc52d2` |
| `TimelockControllerUpgradeable` mastercopy | `0x9760280fED9e760668186334f88b6d763A7d976E` | `0x91b5ed730171b39e69001ea25dcd590fd750793e610a6051dfeeb057bff0bb56` |
| `KpkTimelockDeployer` | `0xdd23Ba8B2c4D3D916605361e29600121DeFC2d9f` | `0xa20d8821acbf67e64e40e113fdc3f2c96e940a02250af7096a6cd11eba876ff2` |
| `Empty` (Avatar Safe sole signer) | `0xA4703438f8cc4fc2C2503a7e43935Da16BA74652` (unchanged) | — |

`Ownable.owner` of the factory and the orchestrator is the **Security Council Safe
`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537` (5-of-8)** on all 21 chains, transferred inside each chain's deploy. Read back
on-chain on 21/21, together with the factory's `kpkSharesMastercopy()` / `timelockDeployer()`, the
orchestrator's `factory()` / `router()` / `linkToken()`, every codehash above, and the timelock
mastercopy's initializer (claimed, inert; exactly one `RoleGranted` on every chain). The factory has no
infrastructure setters. The orchestrator owner still controls the CCIP wiring
(`configure`, `setChainSelector(s)` / `removeChainSelector`, withdrawals). The CCIP selector registry
is **seeded in the constructor** (19 chains), so there is no post-deploy seeding step. Robinhood and
Arc are deployed but are **not** among those 19; see their notes below.

Chains: ethereum, optimism, gnosis, base, arbitrum, bnb, polygon, avalanche, celo, linea, scroll,
sonic, unichain, worldchain, hyperevm, mantle, plasma, ink, berachain, robinhood, arc. **Excluded:** bob, katana. Per-chain
blocks and creation transactions are in [`script/deployed-infra.json`](../script/deployed-infra.json).

**Source verification** (read back 2026-09-30, Robinhood 2026-10-06, Arc 2026-11-10; 5 contracts per chain): **complete, with no gaps**.

| Backend | Chains served | Verified |
|---|---|---|
| Sourcify | 21 | 105/105 exact match |
| Etherscan V2 | 19 (not scroll, ink) | 95/95 |
| Blockscout | ethereum, base, arbitrum, polygon, celo, unichain, ink, worldchain, robinhood, arc | 50/50 |
| OKLink | ethereum, optimism, gnosis, base, arbitrum, bnb, polygon, avalanche, linea, scroll, robinhood (not arc) | 55/55 |
| Routescan | ethereum, avalanche, mantle, plasma (not robinhood, arc) | 20/20 |
| Tenderly | 20 (hyperevm is not a Tenderly network) | 100/100 |

Per-chain notes:
- **Ethereum:** the timelock kit (`TimelockControllerUpgradeable` mastercopy + `KpkTimelockDeployer`)
  was already live since 2026-09-21 and was skipped; only the other three were deployed (6 txs).
- **BNB:** the public RPC failed mid-broadcast after the timelock mastercopy's CREATE2 and before its
  `initialize`. The approved `initialize` was sent by hand
  (`0xd456b50fa447da2c2efa67f22eabc382b4069256c1200d6134e2224c6f4179dd`), 326 blocks after the CREATE2.
  It succeeded, which proves nobody initialized it first, and the log shows that single grant. Then the
  remaining 6 txs.
- **HyperEVM:** the timelock mastercopy's CREATE2 and `initialize` were sent as **one** Multicall3
  `aggregate3` transaction in a small block
  (`0xef677b24ac548511411f40221dc887dd3fa3f15b34cc431f24fd8926989c89dc`), so it was never open. Big
  blocks were enabled for the other 7 txs and disabled afterwards. Its `RoleGranted` sender is therefore
  Multicall3.
- **Arbitrum / Arbiscan:** every Etherscan V2 API verification job on chain 42161 sat "Pending in queue"
  for 4+ hours on 2026-09-29, while the same key and inputs verified in minutes on the other 16 chains.
  All five were then verified through Arbiscan's web form (standard-JSON input, the same files), and
  checked by API read-back on 2026-09-30: name, compiler, optimizer, EVM version, license, constructor
  arguments byte-for-byte, a full (not "similar") match, and an ABI identical to the build.
- **Robinhood Chain (chainId `4663`), added 2026-10-06:** 9 txs, all status 1, in blocks
  81745726–81745902, from kpk-deployer `0xAa5A7C7Ea51F276301f881F9CCB501a1dFeF4F72` (nonces 164–172).
  Built from a copy of the frozen clone that only added `script/chains/Deploy_Robinhood.s.sol`, the
  `robinhood` RPC endpoint and the registry entry, so the addresses and codehashes are the ones above.
  The timelock mastercopy's initializer was claimed in the same run (one `RoleGranted`, `DEFAULT_ADMIN`
  to itself). The orchestrator uses router `0x06fC836cf9839B1cd891C440A0a45242DA6Ae1c9` (Router 1.2.0) and
  LINK `0x492641F648a4986844848E0beFE66D14817bCE34`. `Empty` and the MultiSend unwrapper
  (`0xB4Cd4bb764C089f20DA18700CE8bc5e49F369efD`) were already present and were skipped. The Security
  Council Safe there has the same 8 owners as on mainnet, 5-of-8. Verified on Sourcify (exact match),
  Etherscan V2 (robin.etherscan.io, own verification), Blockscout (robinhoodchain.blockscout.com), OKLink
  and Tenderly, 5/5 each; Routescan does not serve 4663. `Empty` is verified on Etherscan and Blockscout
  there.

  **No CCIP to or from Robinhood yet.** 4663 is not in the constructor-seeded registry:
  `chainSelectorOf(4663) == 0` on every orchestrator, Robinhood's included. On Robinhood,
  `deployEverywhere` / `dispatchTo` revert `UnknownChain(4663)` (`onlyWiredChain`), and every other
  chain's `ccipReceive` rejects Robinhood as a source (`InvalidSourceChain`). Single-chain funds deploy
  locally via the orchestrator's `deployLocal` with `sharesChains = [{chainId: 4663, asset}]` and the same asset in `sharesParams.asset`; a topology that does not name 4663 lands only the operational stack there. Fan-out needs the Security Council to call
  `setChainSelector(4663, 6180753054346818345)` on Robinhood **and** on each counterpart chain (the
  selector is Chainlink's `robinhood-mainnet`, also the source selector in Robinhood's onRamp). Those
  calls are prepared as Safe batches in `script/safe-txs/ccip-wire-robinhood/`: Robinhood plus the
  seven chains with a lane to or from it (Ethereum, Base, Arbitrum, BNB, Polygon, Avalanche, HyperEVM);
  execute the seven `2-<counterpart>.json` batches first and `3-robinhood.json` last (see "Wiring a
  chain deployed after the baked registry" in `docs/CCIP_CROSS_CHAIN_DEPLOY.md`).
  `script/ccip-networks.json` marks it `excluded` (outside the baked registry), so `deploy-all.sh` and
  the repo helper `CcipDeployEverywhere.setChainSelectors` never route to it. Once wired, the default
  on-chain `deployEverywhere` on those seven chains includes it; pass `destChainIds` to leave it out.
- **Arc (chainId `5042`), added 2026-11-10:** 9 txs, all status 1, in blocks 30535959–30536227, from
  kpk-deployer `0xAa5A7C7Ea51F276301f881F9CCB501a1dFeF4F72` (nonces 34–42). Built from a fresh clone of
  `main@4df34d1` (#68), whose `src/` is unchanged, and all six runtime codehashes read back equal to
  Robinhood's. The timelock mastercopy was claimed first: its CREATE2 and `initialize` went out as **one**
  Multicall3 `aggregate3` transaction
  (`0x8c56c89e0723f10174f09a2d143190cf1d47f0b5f5c5c754a5c274ad84a55186`, as on HyperEVM), so it was never
  open. It has exactly one `RoleGranted`, `DEFAULT_ADMIN` to itself, with Multicall3 as the sender.
  Then `Deploy_Arc`'s 8 txs, which also onboarded `Empty` through its canonical helper factory. The MultiSend
  unwrapper (`0xB4Cd4bb764C089f20DA18700CE8bc5e49F369efD`) was already present and was skipped. The
  orchestrator uses router `0xB79791184973589c38e114D43Eb8E4588C283A18` (Router 1.2.0) and LINK
  `0x76a443768A5e3B8d1AED0105FC250877841Deb40`. Gas is native USDC. The Security Council Safe there has the
  same 8 owners as on mainnet, 5-of-8. Verified on Sourcify (exact match), Etherscan V2 (arc.etherscan.io,
  own verification), Blockscout (explorer.arc.io, checked in a browser because its API sits behind
  Cloudflare) and Tenderly, 5/5 each. OKLink and Routescan do not serve 5042, and arc-scan.org no longer
  resolves to a routable address. `Empty` is verified on Etherscan and Blockscout there.

  **No CCIP to or from Arc until the Security Council wires it.** 5042 is not in the constructor-seeded
  registry: until then, `deployEverywhere` / `dispatchTo` on Arc revert `UnknownChain(5042)`, and the
  other chains' `ccipReceive` rejects Arc as a source. Arc's lanes run both ways with Ethereum, Base and
  Polygon only. `script/safe-txs/ccip-wire-arc/` (from `script/wire-chain.sh arc`) holds the batches:
  execute `2-ethereum.json`, `2-base.json` and `2-polygon.json` first and `3-arc.json` last. There is no
  step 1, because Arc's own seeded registry already knows those three. Like Robinhood, it stays
  `excluded` in `script/ccip-networks.json`. Once wired, the default on-chain `deployEverywhere` on
  Ethereum, Base and Polygon includes Arc as a paid destination; pass `destChainIds` to leave it out.

> **The deployed timelock kit must not move.** Any edit to `src/KpkTimelockDeployer.sol`, its import
> graph (including `src/interfaces/IKpkTimelockDeployer.sol` and `src/interfaces/IRoles.sol`), or a
> global compiler setting forks it. `test/DeployedKitSync.t.sol` forks mainnet and asserts the source
> still predicts the live kit; `test/FactoryAddressSync.t.sol` pins the other three predictions.

> **The rollout constraint at the end of the salt-v3 section below applies in full.** No fund may straddle salt v3
> and salt v4 across chains: the factory's address is inside each Avatar Safe's `setup()` initializer.

---

## `KpkSharesReferral` mastercopy — upgrade target for referral codes (not yet deployed)

| Contract | CREATE2 address (same on every chain) | Salt |
|---|---|---|
| `KpkSharesReferral` mastercopy | `0xc130bE3d9B02e56f05CFC4127B0D4d161f7cdfbA` | `keccak256(abi.encodePacked("KpkSharesReferralMastercopy", uint256(1)))` |

A `KpkShares` subclass adding `requestSubscriptionWithReferral` and the `SubscriptionReferral` event
(spec: `docs/specs/2026-12-14-subscription-referral-design.md`). It is **not a factory input**: the salt-v4
factory keeps `0x729F…72fC`, and funds it deploys run plain `KpkShares`. A fund opts in by its admin calling
`upgradeToAndCall(0xc130…dfbA, "")`. It lives in its own files, so it moves no salt-v4 address.

Deployed by `script/DeployKpkSharesReferral.s.sol`, which refuses to deploy unless its prediction equals its
`EXPECTED_REFERRAL_MASTERCOPY` (the address above); `test/ReferralMastercopySync.t.sol` asserts they agree.
Derived from `feat/subscription-referral` in a clean tree (9 remappings, `FactoryAddressSync` green) with
forge 1.7.1 and solc 0.8.34. Deploy from a fresh clone of the merged commit, then record each chain's
runtime codehash here and add a mainnet fork assertion in the style of `test/DeployedKitSync.t.sol`.

**Fund upgrades.** `script/base/ReferralUpgrade.sol` lists the live funds with their admins (read on-chain
2026-12-14): six Ethereum and three Robinhood funds behind per-fund `TimelockController`s (3-day delay, OIV Safe
`0x8b88…A537` proposer, open executor), and HYPE Split on HyperEVM behind its own Safe `0x057d…E8e1` (1 of 5, no
timelock). `script/ReferralUpgradeBatches.s.sol` writes the Safe batches for a set of funds into
`script/safe-txs/referral-upgrade-<slug>/` (schedule + execute for timelocked funds, one direct upgrade for the HYPE
Safe), and `test/ReferralUpgradeFork.t.sol` runs every fund's upgrade and a referral subscription through its real
admin on a fork, plus each committed batch exactly as written. Pilot: `referral-upgrade-usd-alpha` (kUSD). Schedule
only after the mastercopy is deployed on that chain and its codehash read back.

---

## Superseded — salt v3 (existing funds only: XAUt Carry, WBTC Carry)

Deployed **2026-07-24**. The MultiSend unwrap-adapter fix changed `KpkOivFactory`'s runtime, so its CREATE2 address moved; `KpkSharesDeployer` takes the factory address as a constructor argument and `CcipOivDeployer` takes it as an immutable, so **all three moved together**. Only `Empty` keeps its address. Salts are `uint256(3)`.

Rolled out **EOA-owned first** (so the mainnet orchestrator's selector registry could be seeded by the deployer), then `Ownable.owner` on the factory + orchestrator was transferred to the OIV governance Safe `0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`. Verified on-chain post-handover: `owner() == Safe` on **19/19** chains for both contracts, and the registry holds **18 destinations**.

| Contract | Salt-v3 address |
|---|---|
| `KpkOivFactory` | `0xbafbca1804B6e46D4c54Cac0A0273F5B2A8F677F` |
| `KpkSharesDeployer` | `0xea084E763F8535CBe28759b990F963BeDf60be9a` |
| `CcipOivDeployer` (orchestrator) | `0x6F2A3D35Ff275d6B76dB47eFB0Da1b2358daf11b` |
| `Empty` (Avatar Safe sole signer) | `0xA4703438f8cc4fc2C2503a7e43935Da16BA74652` (unchanged) |

Chains (19): ethereum, optimism, gnosis, base, arbitrum, bnb, polygon, avalanche, celo, linea, scroll, sonic, unichain, worldchain, hyperevm, mantle, plasma, ink, berachain. Per-chain deploy block / tx in [`script/deployed-infra.json`](../script/deployed-infra.json). **Excluded (no infra):** `bob`, `katana`.

**Source-verified on six independent backends**, every figure confirmed by a read rather than a tool exit code: **Sourcify v2** 57/57 (3 contracts × all 19 chains, exact-match, and it auto-propagated to Etherscan + Routescan + Blockscout); **Etherscan V2** 51/51 across its 17 chains (`scroll` and `ink` are off V2 — Blockscout covers them); **Blockscout** 30/30 on 10 instances; **OKLink** 30/30 on its 10 chains (ethereum, optimism, gnosis, base, arbitrum, bnb, polygon, avalanche, linea, scroll); **Routescan** 15/15 on its 5 chains; **Tenderly** 54/57 public (hyperevm is not a supported Tenderly network). `Empty` is covered on Etherscan V2 + Blockscout only — a no-logic contract fails every exact-bytecode-match backend, which is structural rather than a gap. Full matrix in the `verification` block of [`script/deployed-infra.json`](../script/deployed-infra.json).

> **OKLink re-verification.** Use [`script/verify/oklink_verify.py`](../script/verify/oklink_verify.py) — it is idempotent and safe to re-run. Read its responses carefully: a submit answering `{"code":"50026","msg":"System error, please try again later."}` means **already verified**, *not* rate-limiting (that misreading cost a session and left this backend recorded as indeterminate when it was complete). `code 0` means the target was *not* verified and a job was just queued, so the sweep doubles as both the status check and the fix.

> **HyperEVM note.** As with salt v2, the deploy needed Hyperliquid "big blocks" enabled for the deployer (`usingBigBlocks` L1 action) — the ~7.6M-gas factory deploy exceeds the ~3M small-block cap. Big blocks were disabled again afterwards.

> **Selector-registry note — HISTORICAL from salt v4 onward.** The orchestrator now seeds its registry in the **constructor**, so none of the below applies to a salt-v4 deployment: there is no seeding step, nothing to do before handover, and `bob`/`katana` are excluded by construction (pinned by `test/CcipNetworksSync.t.sol::test_bakedTopologyMatchesRegistry`). Kept because it explains the salt-v3 rollout and why the change was made. Previously: a freshly CREATE2'd orchestrator started with an **empty** `chainId → CCIP selector` registry; the salt-v2 registry does not carry over. Seeding is owner-only, so it must happen from the EOA **before** handover or it becomes a Safe transaction. The seeding script initially wrote **20** entries — `bob` and `katana` are `READY-AFTER-EMPTY` in `ccip-networks.json` and so read as seedable even though no infra exists there — and both were removed with `removeChainSelector` while the EOA still owned the orchestrator. Left in place they would have made the no-array `deployEverywhere` fan out to two dead chains, spending non-refundable CCIP fees on messages whose delivery reverts. `_seedable` now honours an `excluded` flag, pinned by [`test/SelectorSeedScope.t.sol`](../test/SelectorSeedScope.t.sol).

> ### ⚠️ Build these from a clean clone, not a working tree
>
> `foundry.toml` leaves `bytecode_hash` at its default, so the solc **metadata hash is embedded in the creation code** — and that hash covers the *source paths* of every dependency, not just their content. The addresses above are therefore a property of the build environment as much as of the code:
>
> - Editing a single NatSpec line in `IRoles.sol` moved the factory address.
> - An untracked `lib/openzeppelin-contracts/` in a working tree makes forge remap `@openzeppelin/contracts/` to it instead of the nested copy under `lib/openzeppelin-contracts-upgradeable/`. Same OZ version (5.0.2), same behaviour, **different address** — because the paths baked into the metadata differ.
> - Nested submodules left off their pinned commits shift it again.
> - **Stray untracked `ds-test/` directories under `lib/` shift it too** (confirmed 2026-07-28). The nested `forge-std` copies have no `.gitmodules`, so `ds-test` is *not* a registered submodule and a recursive clone never creates it — but if a `lib/.../forge-std/lib/ds-test` exists locally, forge emits an extra `ds-test/=…` remapping (10 remappings instead of 9) and every predicted address moves. There are **two** such spots (under `openzeppelin-contracts-upgradeable/lib/forge-std` and under `.../openzeppelin-contracts/lib/forge-std`); deleting only one just relocates the remapping to the other and yields a third wrong address. Delete both.
>
> **Fastest way to tell whether a tree has drifted** — diff its remappings against a clean clone's; any difference is the problem:
>
> ```bash
> diff <(forge remappings | sort) <(cd /path/to/fresh-clone && forge remappings | sort)
> ```
>
> Run `forge clean` before trusting a re-run: a cached-artifact re-run finishes in milliseconds and re-prints the *old* address, which looks like a confirmed result.
>
> The values above were produced by a **fresh `git clone --recurse-submodules`** of this branch and match what CI computes, which is the only reproducible reference. A local tree that has drifted will silently produce different bytecode — which would also break explorer source verification, since verification compares metadata. CI's forge version is **pinned** in `.github/workflows/test.yml` for the same reason; bump it only alongside a deliberate re-derivation of these addresses.
>
> **Any future rollout: clone fresh and run `test/FactoryAddressSync.t.sol` there.** It pins all three addresses, so a green run in a clean clone confirms the table matches what will actually deploy. A red run in a *working tree* usually means the tree has drifted, not that the table is wrong — check against a clean clone before changing any constant. The salt-v3 addresses above were produced this way, from a clone of `main` at `9120f63`.

> **Rollout constraint — no fund may straddle two factory versions.** `_deployAndWireStack` enables the factory as a setup-time module on the Avatar Safe, so the factory's own address is inside the Safe's `setup()` initializer, and the Safe's address derives from `keccak(initializer)`. The same `(caller, salt)` run through a v2 factory on one chain and a v3 factory on another therefore produces **different Avatar Safe addresses** — silently, with nothing on-chain to detect the mismatch. You would discover it when bridged assets land at an address the other chain's stack does not control. v4 is now live on 20 chains (19 wired for CCIP, plus Robinhood), so deploy new funds only through the salt-v4 factory at the top of this file; a fund born on v3 (XAUt Carry, WBTC Carry) is extended only through the v3 stack above.

---

## The kUSD fund's stack — pre-v2.1.1 factory `0x0d94…d420`

> **Not a historical record — this is where a live fund runs.** Everything from here down describes the pre-patch build embedding the vulnerable Roles Modifier **v2.1.0**. It is documented because **the kUSD fund below still lives on it** (mainnet + Optimism/Gnosis/Base/Arbitrum), so these are the addresses you need to operate or audit that fund. **Never deploy anything new through it** — use the salt-v4 factory at the top of this file. `script/base/OivChainDeploy.sol` keeps this factory address as `LEGACY_FACTORY` and `script/DeployCcipOivDeployer.s.sol` refuses to wire it into an orchestrator, pinned by [`test/FactoryAddressSync.t.sol`](../test/FactoryAddressSync.t.sol).
>
> Superseded infra that **nothing uses** — the salt-v1 and salt-v2 builds — is deliberately **not** recorded here. This file carries only the current infra plus the stack a live fund depends on. Older generations remain on-chain and are recoverable from git history if ever needed.

## Common (CREATE2 — same address on every chain)

These two contracts have identical bytecode + constructor arguments on every chain, so CREATE2 places them at the same address everywhere.

| Component | Address |
|---|---|
| `KpkOivFactory` | `0x0d94255fdE65D302616b02A2F070CdB21190d420` |
| `KpkSharesDeployer` | `0xA4B485Efe30F2b1D277b7A2279310239B26775F0` |

The salt scheme: `keccak256(abi.encodePacked("KpkOivFactory", uint256(1)))` and `keccak256(abi.encodePacked("KpkSharesDeployer", uint256(1)))`. Bump the version uint to redeploy at a fresh address (e.g. after a constructor or bytecode change).

---

## Roles (final state on every factory, post-deploy handoff)

| Role | Holder | Type |
|---|---|---|
| `Ownable.owner` (final) | `0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537` | OIV Safe (5/N threshold, same address on every chain) |
| Deployer EOA (post-handoff) | `0xAa5A7C7Ea51F276301f881F9CCB501a1dFeF4F72` | EOA — holds **no** privileged role on any factory after `transferOwnership` lands. |

The deploy flow is per-chain via `script/chains/Deploy_<Chain>.s.sol` (which runs `OivChainDeploy._runChain`): `Empty` and MultiSendUnwrapper preflight, then both mastercopies and `KpkTimelockDeployer`, and only THEN the factory — that order is mandatory, because the factory takes the shares mastercopy and the timelock deployer as constructor arguments. All four go through the canonical CREATE2 deployer with the EOA as initial owner, then `transferOwnership` to the OIV Safe. There are no `setKpkSharesMastercopy` / `setTimelockDeployer` calls any more: those setters were deleted, so onboarding still gets exactly one attempt per chain and a mistake still needs a new factory generation, but the mis-wired-and-live state they made possible no longer exists. **`script/DeployKpkOivFactory.s.sol` cannot onboard a chain, and no longer tries**: it is read-only and broadcasts nothing at all. (It used to run `vm.startBroadcast()` and two CREATE2 deployments while the header called it a verifier, so invoked as documented — without `--broadcast` — it printed `[OK] KpkOivFactory deployed at ...` for state that never reached the chain.) It survives as a **verifier**: run it against an onboarded chain (no `--broadcast`) and it asserts the factory's owner, canonical `timelockDeployer` and expected `kpkSharesMastercopy`. (The per-chain rows below record a `setKpkSharesDeployer` transaction: that was the salt-v3 setter, kept as history.)

---

## Per-chain status

| Chain | ID | Status |
|---|---|---|
| Ethereum Mainnet | 1 | ✅ deployed |
| Optimism | 10 | ✅ deployed |
| Gnosis | 100 | ✅ deployed |
| Base | 8453 | ✅ deployed |
| Arbitrum | 42161 | ✅ deployed |

Each per-chain entry below is filled in as the deploy lands on that chain.

### Ethereum Mainnet (chainId `1`)

| Component | Address |
|---|---|
| `KpkOivFactory` | [`0x0d94255fdE65D302616b02A2F070CdB21190d420`](https://etherscan.io/address/0x0d94255fdE65D302616b02A2F070CdB21190d420) |
| `KpkSharesDeployer` | [`0xA4B485Efe30F2b1D277b7A2279310239B26775F0`](https://etherscan.io/address/0xA4B485Efe30F2b1D277b7A2279310239B26775F0) |
| Owner (final) | [`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`](https://etherscan.io/address/0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537) (OIV Safe) |

Deployed in block [`24989059`](https://etherscan.io/block/24989059). Transactions:

| Step | Tx hash |
|---|---|
| Factory CREATE2 deploy | [`0x9fb4d24bea8f94c64e68ff32046c7e9f37584308fb15825cac43a4db5db76386`](https://etherscan.io/tx/0x9fb4d24bea8f94c64e68ff32046c7e9f37584308fb15825cac43a4db5db76386) |
| Deployer CREATE2 deploy | [`0x1711067f4b9c24219767273caa303ac0506b18b06ac17b9d0dda6d1c77c4ee0b`](https://etherscan.io/tx/0x1711067f4b9c24219767273caa303ac0506b18b06ac17b9d0dda6d1c77c4ee0b) |
| `setKpkSharesDeployer` | [`0x02c6c83007d362d099b70d95a04128770f77e06a615d46cf1a1cf87279ca695c`](https://etherscan.io/tx/0x02c6c83007d362d099b70d95a04128770f77e06a615d46cf1a1cf87279ca695c) |
| `transferOwnership` → OIV Safe | [`0xdd69ec06df380d21af75192db643d38e3aac4372f5a4384cbffa878b59d6aaa4`](https://etherscan.io/tx/0xdd69ec06df380d21af75192db643d38e3aac4372f5a4384cbffa878b59d6aaa4) |

Independent on-chain verification (post-deploy):
- `factory.owner()` = OIV Safe ✓
- `factory.kpkSharesDeployer()` = `0xA4B485Ef...75F0` ✓
- `KpkSharesDeployer.factory()` = `0x0d94255f...d420` ✓

---

# kpk USD Alpha Fund (kUSD) — first fund deployed via the factory

Deployed 2026-04-30 from caller `0xAa5A7C7Ea51F276301f881F9CCB501a1dFeF4F72` via:
- `KpkOivFactory.deployOiv(...)` on mainnet — deploys all 7 contracts (5-contract operational stack + KpkShares impl + KpkShares proxy).
- `KpkOivFactory.deployStack(...)` on each sidechain — deploys the 5-contract stack only. The KpkShares fund lives on mainnet; sidechains hold bridged portfolio assets in the matching Avatar Safe.

Salt: `uint256(keccak256("kpk-USD-Alpha-Fund-prod-v1"))`. Caller is mixed into salt derivation, so re-running this deploy from any other EOA would produce different addresses.

Script: [`script/DeployOiv.s.sol`](../script/DeployOiv.s.sol) — its `deployOiv` entry point was used on mainnet and its `deployStack` entry point on each sidechain.

## Common (CREATE2 — same address on every chain)

The cross-flow invariant in `KpkOivFactory` produces identical addresses for the 5-contract stack on every chain when `(caller, salt, managerSafe.owners, threshold)` match. The KpkShares impl + proxy live only on mainnet.

| Component | Address |
|---|---|
| **Avatar Safe** (portfolioSafe — holds fund assets) | [`0x38F6a1B46144fAEe6a6D9F79D8dE264C18e23848`](https://etherscan.io/address/0x38F6a1B46144fAEe6a6D9F79D8dE264C18e23848) |
| **Manager Safe** (operational multisig — holds OPERATOR + receives fees) | [`0x7Bb5e307eDf80630f153BD28789b4365eFe4cce3`](https://etherscan.io/address/0x7Bb5e307eDf80630f153BD28789b4365eFe4cce3) |
| Exec Roles Modifier | [`0xd8e63D2ca7A098E2B939BF4733e94C5768D3B966`](https://etherscan.io/address/0xd8e63D2ca7A098E2B939BF4733e94C5768D3B966) |
| Sub Roles Modifier | [`0xB15400Bb735CF9d91E09d097f2dA588ebe760D49`](https://etherscan.io/address/0xB15400Bb735CF9d91E09d097f2dA588ebe760D49) |
| Manager Roles Modifier | [`0x988A15711CCDF16C06010bb41AaEBF39e407cD7F`](https://etherscan.io/address/0x988A15711CCDF16C06010bb41AaEBF39e407cD7F) |

## Mainnet only

| Component | Address |
|---|---|
| KpkShares implementation | [`0x18b97206ca50982d51E9943ff53Cb9d8A238e939`](https://etherscan.io/address/0x18b97206ca50982d51E9943ff53Cb9d8A238e939) |
| **KpkShares UUPS proxy (the kUSD fund)** | [**`0x6D1a4C0878aD24793b1655ae1f78Cfa4522Ba765`**](https://etherscan.io/address/0x6D1a4C0878aD24793b1655ae1f78Cfa4522Ba765) |

## Configuration

| Field | Value |
|---|---|
| Base asset | USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` |
| Additional assets | USDT `0xdAC17F958D2ee523a2206206994597C13D831ec7` (canDeposit + canRedeem) |
| Subscription request TTL | 259200 s (3 days) |
| Redemption request TTL | 259200 s (3 days) |
| Management fee rate | 300 bps (3%) |
| Redemption fee rate | 150 bps (1.5%) |
| Performance fee module | `address(0)` (disabled) |
| Performance fee rate | 0 |

## Roles (post-deploy state on every chain)

| Role | Holder |
|---|---|
| `DEFAULT_ADMIN_ROLE` on KpkShares (mainnet) | Staging Sec Council Safe `0x9D73C053afcbF6CD5c8986C3f049fD2Ce005730C` (1/4) — to be transferred to the production Sec Council once policies are configured |
| `OPERATOR` on KpkShares (mainnet) | Manager Safe `0x7Bb5…cce3` (auto-wired by factory) |
| Exec Roles Modifier owner | OIV Safe `0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537` — verified on-chain 2026-07-24 on all five fund chains. This row previously read "Staging Sec Council Safe `0x9D73…730C`", which was the deploy-time owner; ownership has since moved and the doc had not been updated. |
| Sub Roles Modifier owner | Manager Safe `0x7Bb5…cce3` |
| Manager Roles Modifier owner | Manager Safe `0x7Bb5…cce3` |
| Avatar Safe → KpkShares allowance (mainnet) | USDC + USDT both at `type(uint256).max` |
| Deployer EOA `0xAa5A…4F72` (post-deploy) | No role on any deployed contract — factory renounced its temporary `DEFAULT_ADMIN_ROLE` and self-disabled as Avatar Safe module before each broadcast returned |

## Manager Safe configuration

5 owners, threshold 1 (raise later as ergonomics allow):
- `0x524075B4d1C91F91F27893f4640ca980785d1e58`
- `0xAc12293749b4D9e7bb4c33608d39E089135E3521`
- `0x9F230218cf7FDe6A9246e6f8CB0b888377E92639`
- `0x4102E0743DA668EB2f55E90c96ef8EF4e621879c`
- `0xE2679499b74cCc5dfd4AA78462FB7A1D4Be386E5`

## Per-chain status

| Chain | ID | Entry point | Block | Tx hash |
|---|---|---|---|---|
| Ethereum Mainnet | 1 | `deployOiv` | [`24994108`](https://etherscan.io/block/24994108) | [`0x92787688bf6dc99ff5cb557d831fb7c26031a96c1c26a0828d9dd8535d34635e`](https://etherscan.io/tx/0x92787688bf6dc99ff5cb557d831fb7c26031a96c1c26a0828d9dd8535d34635e) |
| Optimism | 10 | `deployStack` | [`150984640`](https://optimistic.etherscan.io/block/150984640) | [`0x7e604682e009f49566d846179fe566de838c53444bbb44e82750891d494970e1`](https://optimistic.etherscan.io/tx/0x7e604682e009f49566d846179fe566de838c53444bbb44e82750891d494970e1) |
| Gnosis Chain | 100 | `deployStack` | [`45937391`](https://gnosisscan.io/block/45937391) | [`0x8b14740890a9dfca92d1d1f01fcfbd770367a220bedb8f40ace4f16f1f33a0a2`](https://gnosisscan.io/tx/0x8b14740890a9dfca92d1d1f01fcfbd770367a220bedb8f40ace4f16f1f33a0a2) |
| Base | 8453 | `deployStack` | [`45389247`](https://basescan.org/block/45389247) | [`0xa2ffe561b745fac6c0b578e88f5b1f1332e91bc5ceb93c9331b374ed0cb71e6e`](https://basescan.org/tx/0xa2ffe561b745fac6c0b578e88f5b1f1332e91bc5ceb93c9331b374ed0cb71e6e) |
| Arbitrum One | 42161 | `deployStack` | [`457981364`](https://arbiscan.io/block/457981364) | [`0xdc40da0d78a9e3ad8bf700f7490067f488432c86d9f9fc0684264b36cdfed3a0`](https://arbiscan.io/tx/0xdc40da0d78a9e3ad8bf700f7490067f488432c86d9f9fc0684264b36cdfed3a0) |

## Verification status

All 25 stack contracts (5 components × 5 chains) are auto-recognised on Etherscan v2 via similar-bytecode match against the canonical Gnosis Safe v1.4.1 singleton (`0x4167…461a`) and the Zodiac Roles Modifier mastercopy. The `KpkShares` implementation on mainnet is verified via the same standard-json bundle that was accepted for `KpkSharesDeployer`. The ERC1967Proxy at `0x6D1a…a765` is auto-tagged as a proxy pointing at the verified impl, so the kUSD address renders the audited KpkShares ABI in Read/Write-as-Proxy.

## Independent on-chain verification (post-deploy, mainnet)

```
hasRole(DEFAULT_ADMIN_ROLE, stagingSC)             = true
hasRole(OPERATOR, ManagerSafe)                     = true
hasRole(DEFAULT_ADMIN_ROLE, factory)               = false  (factory renounced)
portfolioSafe()                                    = AvatarSafe
feeReceiver()                                      = ManagerSafe
subscriptionRequestTtl()                           = 259200
redemptionRequestTtl()                             = 259200
managementFeeRate() / redemptionFeeRate()          = 300 / 150
performanceFeeRate() / performanceFeeModule()      = 0 / 0x0
USDC.allowance(AvatarSafe, KpkShares)              = uint256.max
USDT.allowance(AvatarSafe, KpkShares)              = uint256.max
AvatarSafe.isModuleEnabled(factory)                = false  (factory self-disabled)
AvatarSafe.isModuleEnabled(execRolesModifier)      = true
execRolesModifier.owner()                          = stagingSC
execRolesModifier.avatar() / target()              = AvatarSafe / AvatarSafe
subRolesModifier.owner()                           = ManagerSafe
subRolesModifier.target()                          = execRolesModifier
managerRolesModifier.owner() / avatar() / target() = ManagerSafe / ManagerSafe / ManagerSafe
```

## Phase-2 handoff (when policies are ready)

From the staging Sec Council Safe `0x9D73…730C`:

1. `execRolesModifier.transferOwnership(<prodSecCouncil>)`
2. `kpkShares.grantRole(DEFAULT_ADMIN_ROLE, <prodSecCouncil>)` — must precede revoke
3. `kpkShares.revokeRole(DEFAULT_ADMIN_ROLE, 0x9D73…730C)`

### Optimism (chainId `10`)

| Component | Address |
|---|---|
| `KpkOivFactory` | [`0x0d94255fdE65D302616b02A2F070CdB21190d420`](https://optimistic.etherscan.io/address/0x0d94255fdE65D302616b02A2F070CdB21190d420) |
| `KpkSharesDeployer` | [`0xA4B485Efe30F2b1D277b7A2279310239B26775F0`](https://optimistic.etherscan.io/address/0xA4B485Efe30F2b1D277b7A2279310239B26775F0) |
| Owner (final) | [`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`](https://optimistic.etherscan.io/address/0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537) (OIV Safe) |

Deployed in block [`150953232`](https://optimistic.etherscan.io/block/150953232). Transactions:

| Step | Tx hash |
|---|---|
| Factory CREATE2 deploy | [`0x3c8b951ccfac37199811b401ac43067e220d281e4d517c69a20f31a1829ec845`](https://optimistic.etherscan.io/tx/0x3c8b951ccfac37199811b401ac43067e220d281e4d517c69a20f31a1829ec845) |
| Deployer CREATE2 deploy | [`0x298c3a4310181c68a28b55ac096100ce69a95f0ebf9d429f592ab19e5c439d2d`](https://optimistic.etherscan.io/tx/0x298c3a4310181c68a28b55ac096100ce69a95f0ebf9d429f592ab19e5c439d2d) |
| `setKpkSharesDeployer` | [`0x439d7e9ce77ebbca2e3111adb7b868fde4a73cd62840a42ec4f3473de5780d1a`](https://optimistic.etherscan.io/tx/0x439d7e9ce77ebbca2e3111adb7b868fde4a73cd62840a42ec4f3473de5780d1a) |
| `transferOwnership` → OIV Safe | [`0xc19f706eaf71e207395c17170d0ee8fbe3c56662d0c3474c5f6bb56b17c6e73f`](https://optimistic.etherscan.io/tx/0xc19f706eaf71e207395c17170d0ee8fbe3c56662d0c3474c5f6bb56b17c6e73f) |

Independent on-chain verification (post-deploy):
- `factory.owner()` = OIV Safe ✓
- `factory.kpkSharesDeployer()` = `0xA4B485Ef...75F0` ✓
- `KpkSharesDeployer.factory()` = `0x0d94255f...d420` ✓

### Gnosis Chain (chainId `100`)

| Component | Address |
|---|---|
| `KpkOivFactory` | [`0x0d94255fdE65D302616b02A2F070CdB21190d420`](https://gnosisscan.io/address/0x0d94255fdE65D302616b02A2F070CdB21190d420) |
| `KpkSharesDeployer` | [`0xA4B485Efe30F2b1D277b7A2279310239B26775F0`](https://gnosisscan.io/address/0xA4B485Efe30F2b1D277b7A2279310239B26775F0) |
| Owner (final) | [`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`](https://gnosisscan.io/address/0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537) (OIV Safe) |

Deployed in block [`45925261`](https://gnosisscan.io/block/45925261). Transactions:

| Step | Tx hash |
|---|---|
| Factory CREATE2 deploy | [`0x1caecc6f743ea12273606867ef2e02f0e598c9c21b99bca4d2b69b2ae62074ab`](https://gnosisscan.io/tx/0x1caecc6f743ea12273606867ef2e02f0e598c9c21b99bca4d2b69b2ae62074ab) |
| Deployer CREATE2 deploy | [`0x8e1419239e8256d5a0899272850057a9374a47bb5dd7a1a3a76b7afed2cab5f7`](https://gnosisscan.io/tx/0x8e1419239e8256d5a0899272850057a9374a47bb5dd7a1a3a76b7afed2cab5f7) |
| `setKpkSharesDeployer` | [`0x535754b20a4c0b444eb51d310e550f9ba6b396224588beef73fe05416c9a0786`](https://gnosisscan.io/tx/0x535754b20a4c0b444eb51d310e550f9ba6b396224588beef73fe05416c9a0786) |
| `transferOwnership` → OIV Safe | [`0x7640681a925d69cc3a8f54d8114ff89a7d8d4ac0607c0fe539d3ffb886eec01b`](https://gnosisscan.io/tx/0x7640681a925d69cc3a8f54d8114ff89a7d8d4ac0607c0fe539d3ffb886eec01b) |

Independent on-chain verification (post-deploy):
- `factory.owner()` = OIV Safe ✓
- `factory.kpkSharesDeployer()` = `0xA4B485Ef...75F0` ✓
- `KpkSharesDeployer.factory()` = `0x0d94255f...d420` ✓

### Base (chainId `8453`)

| Component | Address |
|---|---|
| `KpkOivFactory` | [`0x0d94255fdE65D302616b02A2F070CdB21190d420`](https://basescan.org/address/0x0d94255fdE65D302616b02A2F070CdB21190d420) |
| `KpkSharesDeployer` | [`0xA4B485Efe30F2b1D277b7A2279310239B26775F0`](https://basescan.org/address/0xA4B485Efe30F2b1D277b7A2279310239B26775F0) |
| Owner (final) | [`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`](https://basescan.org/address/0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537) (OIV Safe) |

Deployed in block [`45358023`](https://basescan.org/block/45358023). Transactions:

| Step | Tx hash |
|---|---|
| Factory CREATE2 deploy | [`0x21b9fd03ae9d8c2b1865464e615163e54c035e2a18cac7ad6e8891b962fc79bf`](https://basescan.org/tx/0x21b9fd03ae9d8c2b1865464e615163e54c035e2a18cac7ad6e8891b962fc79bf) |
| Deployer CREATE2 deploy | [`0x1e6c9efd6c506fa19ecdba60458285059b71bcd150e94468fe7e6d8cff93c51a`](https://basescan.org/tx/0x1e6c9efd6c506fa19ecdba60458285059b71bcd150e94468fe7e6d8cff93c51a) |
| `setKpkSharesDeployer` | [`0x1042824163532c1f44d1fcd9c09c0e24a9637ee599c0e8da486e2e510884849e`](https://basescan.org/tx/0x1042824163532c1f44d1fcd9c09c0e24a9637ee599c0e8da486e2e510884849e) |
| `transferOwnership` → OIV Safe | [`0x7bf3e24f79be3f3b19733b8e82212143d692db63d470559db0dc2ef3a6e2e237`](https://basescan.org/tx/0x7bf3e24f79be3f3b19733b8e82212143d692db63d470559db0dc2ef3a6e2e237) |

Independent on-chain verification (post-deploy):
- `factory.owner()` = OIV Safe ✓
- `factory.kpkSharesDeployer()` = `0xA4B485Ef...75F0` ✓
- `KpkSharesDeployer.factory()` = `0x0d94255f...d420` ✓

### Arbitrum One (chainId `42161`)

| Component | Address |
|---|---|
| `KpkOivFactory` | [`0x0d94255fdE65D302616b02A2F070CdB21190d420`](https://arbiscan.io/address/0x0d94255fdE65D302616b02A2F070CdB21190d420) |
| `KpkSharesDeployer` | [`0xA4B485Efe30F2b1D277b7A2279310239B26775F0`](https://arbiscan.io/address/0xA4B485Efe30F2b1D277b7A2279310239B26775F0) |
| Owner (final) | [`0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537`](https://arbiscan.io/address/0x8b884f80B3B839F52b6cE168f133e7a5D1f0A537) (OIV Safe) |

Deployed in blocks `457733433`-`457733445` (Arbitrum sequencer split the 4 txs across 4 sequential blocks). Transactions:

| Step | Tx hash |
|---|---|
| Factory CREATE2 deploy | [`0x355ca8d5c0f8bd7cb3fb28342be0f22f30af122ec67bdbdb3439de1912e306b0`](https://arbiscan.io/tx/0x355ca8d5c0f8bd7cb3fb28342be0f22f30af122ec67bdbdb3439de1912e306b0) |
| Deployer CREATE2 deploy | [`0x8b994fbf5a133e0e8802ea5672de9e99f69bc2ea9ae6a5c6421f91ec96e83a2a`](https://arbiscan.io/tx/0x8b994fbf5a133e0e8802ea5672de9e99f69bc2ea9ae6a5c6421f91ec96e83a2a) |
| `setKpkSharesDeployer` | [`0xec16b7d01b9dc30d853ea722446d4302665e43f1dbe9586af66f070a0dbd7b12`](https://arbiscan.io/tx/0xec16b7d01b9dc30d853ea722446d4302665e43f1dbe9586af66f070a0dbd7b12) |
| `transferOwnership` → OIV Safe | [`0x36e17f7f6f5ad1aad344c5eef9c922cae400e8e0a54da3ae14a96935a0a1b5eb`](https://arbiscan.io/tx/0x36e17f7f6f5ad1aad344c5eef9c922cae400e8e0a54da3ae14a96935a0a1b5eb) |

Independent on-chain verification (post-deploy):
- `factory.owner()` = OIV Safe ✓
- `factory.kpkSharesDeployer()` = `0xA4B485Ef...75F0` ✓
- `KpkSharesDeployer.factory()` = `0x0d94255f...d420` ✓
