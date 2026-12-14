// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./kpkShares.TestBase.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Vm} from "forge-std/Vm.sol";
import {IkpkSharesReferral} from "src/IkpkSharesReferral.sol";
import {KpkSharesReferral} from "src/KpkSharesReferral.sol";

bytes32 constant SUBSCRIPTION_REQUEST_TOPIC =
    keccak256("SubscriptionRequest(address,uint256,address,address,uint256,uint256,uint64,uint64,uint64)");
bytes32 constant SUBSCRIPTION_REFERRAL_TOPIC = keccak256("SubscriptionReferral(uint256,bytes32)");

/// @notice Deposit asset whose `transferFrom` re-enters the fund once, before moving tokens (the ERC-777
///         `tokensToSend` position), with a referral subscription of its own.
contract ReentrantReferralToken is Mock_ERC20 {
    IkpkSharesReferral internal target;
    uint256 internal innerAssets;
    bytes32 internal innerCode;
    bool internal armed;

    constructor() Mock_ERC20("REENTRANT", 18) {}

    function arm(IkpkSharesReferral fund, uint256 assets, bytes32 code) external {
        target = fund;
        innerAssets = assets;
        innerCode = code;
        armed = true;
        _mint(address(this), assets);
        _approve(address(this), address(fund), type(uint256).max);
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        if (armed) {
            armed = false;
            target.requestSubscriptionWithReferral(innerAssets, 1, address(this), address(this), innerCode);
        }
        return super.transferFrom(from, to, value);
    }
}

/// @notice Deposit asset whose `transferFrom` reverts with no data, as mainnet USDT does on a failed `require`.
contract EmptyRevertToken is Mock_ERC20 {
    constructor() Mock_ERC20("EMPTY", 6) {}

    function transferFrom(address, address, uint256) public pure override returns (bool) {
        assembly {
            revert(0, 0)
        }
    }
}

/// @notice Tests for referral-tagged subscriptions on a fund upgraded to `KpkSharesReferral`
/// @dev `setUp` upgrades the proxy exactly the way a fund's admin does (`upgradeToAndCall` with no call data), so
///      every test below exercises the real post-upgrade surface. The focus is what the feature must not change:
///      the request, its state effects and its reverts stay identical to the plain `requestSubscription` path, and
///      the only addition is the `SubscriptionReferral` event.
contract kpkSharesReferralTest is kpkSharesTestBase {
    KpkSharesReferral internal referral;

    bytes32 constant REFERRAL_CODE = bytes32("kpk");

    function setUp() public virtual override {
        super.setUp();
        address referralImpl = address(new KpkSharesReferral()); // deployed before vm.prank: a `new` expression is the next call
        vm.prank(admin);
        kpkSharesContract.upgradeToAndCall(referralImpl, "");
        referral = KpkSharesReferral(address(kpkSharesContract));
    }

    // ============================================================================
    // Parity With the Plain requestSubscription Path
    // ============================================================================

    function testReferralRequestMatchesPlainRequest() public {
        uint256 assets = _usdcAmount(100);
        uint256 minSharesOut = _sharesAmount(100);

        vm.startPrank(alice);
        uint256 plainId = kpkSharesContract.requestSubscription(assets, minSharesOut, address(usdc), alice);
        uint256 referralId =
            referral.requestSubscriptionWithReferral(assets, minSharesOut, address(usdc), alice, REFERRAL_CODE);
        vm.stopPrank();

        assertEq(referralId, plainId + 1, "referral request must get the next requestId");
        assertEq(kpkSharesContract.requestId(), referralId, "requestId counter must advance exactly once");

        IkpkShares.UserRequest memory plain = kpkSharesContract.getRequest(plainId);
        IkpkShares.UserRequest memory fromReferral = kpkSharesContract.getRequest(referralId);
        _assertEqualRequests(plain, fromReferral);
        assertEq(fromReferral.investor, alice, "investor must be the caller");
        assertEq(fromReferral.assetAmount, assets);
        assertEq(uint8(fromReferral.requestType), uint8(IkpkShares.RequestType.SUBSCRIPTION));
        assertEq(uint8(fromReferral.requestStatus), uint8(IkpkShares.RequestStatus.PENDING));

        assertEq(kpkSharesContract.subscriptionAssets(address(usdc)), 2 * assets, "both paths escrow assets");
        assertEq(usdc.balanceOf(alice), _usdcAmount(2_000_000) - 2 * assets, "caller pays for both requests");
        assertEq(usdc.balanceOf(address(kpkSharesContract)), 2 * assets, "fund holds both escrows");
    }

    function testFuzzReferralRequestMatchesPlainRequest(uint256 assets, bytes32 code) public {
        assets = bound(assets, 1, _usdcAmount(1_000_000));

        vm.startPrank(alice);
        uint256 plainId = kpkSharesContract.requestSubscription(assets, _sharesAmount(100), address(usdc), alice);
        uint256 referralId =
            referral.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), alice, code);
        vm.stopPrank();

        assertEq(referralId, plainId + 1, "referral request must get the next requestId");
        _assertEqualRequests(kpkSharesContract.getRequest(plainId), kpkSharesContract.getRequest(referralId));
        assertEq(kpkSharesContract.subscriptionAssets(address(usdc)), 2 * assets, "both paths escrow assets");
        assertEq(usdc.balanceOf(alice), _usdcAmount(2_000_000) - 2 * assets);
    }

    function testReferralPullsTokensFromCaller() public {
        uint256 assets = _usdcAmount(100);
        uint256 bobUsdcBefore = usdc.balanceOf(bob);
        uint256 bobSharesBefore = kpkSharesContract.balanceOf(bob);

        vm.prank(alice);
        uint256 requestId =
            referral.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), bob, REFERRAL_CODE);

        IkpkShares.UserRequest memory request = kpkSharesContract.getRequest(requestId);
        assertEq(request.investor, alice, "delegatecall must preserve msg.sender: investor is the caller");
        assertEq(request.receiver, bob, "receiver is recorded as given");

        assertEq(usdc.balanceOf(alice), _usdcAmount(2_000_000) - assets, "tokens pulled from the caller");
        assertEq(usdc.balanceOf(bob), bobUsdcBefore, "receiver pays nothing");
        assertEq(kpkSharesContract.balanceOf(bob), bobSharesBefore, "receiver gets nothing before approval");
        assertEq(usdc.balanceOf(address(kpkSharesContract)), assets, "escrow held by the fund");
    }

    // ============================================================================
    // SubscriptionReferral Event
    // ============================================================================

    function testReferralEventOrderAndTopics() public {
        uint256 assets = _usdcAmount(100);

        vm.recordLogs();
        vm.prank(alice);
        uint256 requestId =
            referral.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), alice, REFERRAL_CODE);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 requestAt = logs.length;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != SUBSCRIPTION_REQUEST_TOPIC) continue;
            assertEq(logs[i].emitter, address(kpkSharesContract), "SubscriptionRequest emitted by the fund");
            assertEq(address(uint160(uint256(logs[i].topics[1]))), alice, "SubscriptionRequest investor topic");
            assertEq(address(uint160(uint256(logs[i].topics[2]))), alice, "SubscriptionRequest receiver topic");
            assertEq(address(uint160(uint256(logs[i].topics[3]))), address(usdc), "SubscriptionRequest asset topic");
            (uint256 eventRequestId, uint256 assetsAmount,, uint64 timestamp,,) =
                abi.decode(logs[i].data, (uint256, uint256, uint256, uint64, uint64, uint64));
            assertEq(eventRequestId, requestId, "SubscriptionRequest requestId in data");
            assertEq(assetsAmount, assets, "SubscriptionRequest assetsAmount in data");
            assertEq(uint256(timestamp), block.timestamp, "SubscriptionRequest timestamp in data");
            assertEq(requestAt, logs.length, "exactly one SubscriptionRequest expected");
            requestAt = i;
        }
        assertTrue(requestAt < logs.length, "SubscriptionRequest must be emitted");

        uint256 referralAt = _referralLogIndex(logs);
        assertLt(requestAt, referralAt, "SubscriptionReferral must follow SubscriptionRequest");
        assertEq(logs[referralAt].emitter, address(kpkSharesContract), "SubscriptionReferral emitted by the fund");
        assertEq(logs[referralAt].topics.length, 3, "SubscriptionReferral has signature plus two indexed topics");
        assertEq(uint256(logs[referralAt].topics[1]), requestId, "SubscriptionReferral requestId topic");
        assertEq(logs[referralAt].topics[2], REFERRAL_CODE, "SubscriptionReferral referralCode topic");
    }

    function testReferralZeroCodeStillEmits() public {
        vm.recordLogs();
        vm.prank(alice);
        uint256 requestId = referral.requestSubscriptionWithReferral(
            _usdcAmount(100), _sharesAmount(100), address(usdc), alice, bytes32(0)
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 referralAt = _referralLogIndex(logs);
        assertEq(logs[referralAt].topics.length, 3);
        assertEq(uint256(logs[referralAt].topics[1]), requestId, "referral event carries the request id");
        assertEq(logs[referralAt].topics[2], bytes32(0), "zero code is recorded as given");
    }

    function testFuzzReferralEventCarriesCode(bytes32 code) public {
        vm.recordLogs();
        vm.prank(alice);
        uint256 requestId =
            referral.requestSubscriptionWithReferral(_usdcAmount(100), _sharesAmount(100), address(usdc), alice, code);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 referralAt = _referralLogIndex(logs);
        assertEq(uint256(logs[referralAt].topics[1]), requestId, "referral event carries the request id");
        assertEq(logs[referralAt].topics[2], code, "referral event carries the code as given");
    }

    function testPlainRequestEmitsNoReferralEvent() public {
        vm.recordLogs();
        vm.prank(alice);
        kpkSharesContract.requestSubscription(_usdcAmount(100), _sharesAmount(100), address(usdc), alice);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        for (uint256 i = 0; i < logs.length; i++) {
            assertTrue(
                logs[i].topics.length == 0 || logs[i].topics[0] != SUBSCRIPTION_REFERRAL_TOPIC,
                "plain requestSubscription must not emit SubscriptionReferral"
            );
        }
    }

    // ============================================================================
    // Reverts Bubble From the Plain Path
    // ============================================================================

    function testReferralRevertUnapprovedAssetMatchesPlainPath() public {
        Mock_ERC20 unapprovedToken = new Mock_ERC20("UNAPPROVED", 18);
        unapprovedToken.mint(alice, _usdcAmount(100));
        vm.prank(alice);
        unapprovedToken.approve(address(kpkSharesContract), type(uint256).max);

        bytes memory plainErr = _assertReferralRevertMatchesPlain(
            alice, _usdcAmount(100), _sharesAmount(100), address(unapprovedToken), alice
        );
        assertEq(plainErr, abi.encodeWithSelector(IkpkShares.NotAnApprovedAsset.selector));
    }

    function testReferralRevertInvalidParamsMatchPlainPath() public {
        // zero assets
        bytes memory plainErr = _assertReferralRevertMatchesPlain(alice, 0, _sharesAmount(100), address(usdc), alice);
        assertEq(plainErr, abi.encodeWithSelector(IkpkShares.InvalidArguments.selector));

        // zero minSharesOut
        plainErr = _assertReferralRevertMatchesPlain(alice, _usdcAmount(100), 0, address(usdc), alice);
        assertEq(plainErr, abi.encodeWithSelector(IkpkShares.InvalidArguments.selector));

        // zero receiver
        plainErr =
            _assertReferralRevertMatchesPlain(alice, _usdcAmount(100), _sharesAmount(100), address(usdc), address(0));
        assertEq(plainErr, abi.encodeWithSelector(IkpkShares.InvalidArguments.selector));
    }

    function testReferralRevertInsufficientAllowanceMatchesPlainPath() public {
        address payer = makeAddr("payerWithoutAllowance");
        uint256 assets = _usdcAmount(100);
        usdc.mint(payer, assets); // approved nowhere

        bytes memory plainErr =
            _assertReferralRevertMatchesPlain(payer, assets, _sharesAmount(100), address(usdc), payer);
        assertEq(
            plainErr,
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector, address(kpkSharesContract), uint256(0), assets
            )
        );
    }

    /// @notice Runs the same subscription through the plain and the referral path and asserts both revert with
    ///         byte-identical revert data, i.e. `Address.functionDelegateCall` bubbles the inner revert unchanged.
    function _assertReferralRevertMatchesPlain(
        address caller,
        uint256 assetsIn,
        uint256 minSharesOut,
        address asset,
        address receiver
    ) internal returns (bytes memory plainErr) {
        vm.prank(caller);
        (bool plainOk, bytes memory plainErr_) = address(kpkSharesContract)
            .call(abi.encodeCall(IkpkShares.requestSubscription, (assetsIn, minSharesOut, asset, receiver)));
        vm.prank(caller);
        (bool referralOk, bytes memory referralErr) = address(referral)
            .call(
                abi.encodeCall(
                    IkpkSharesReferral.requestSubscriptionWithReferral,
                    (assetsIn, minSharesOut, asset, receiver, REFERRAL_CODE)
                )
            );

        assertFalse(plainOk, "plain path must revert");
        assertFalse(referralOk, "referral path must revert");
        assertGe(plainErr_.length, 4, "plain path must revert with a custom error"); // selector, args optional
        assertEq(referralErr, plainErr_, "referral must bubble the plain path's revert data");
        plainErr = plainErr_;
    }

    // ============================================================================
    // Feature Probe
    // ============================================================================

    function testReferralVersionOnUpgradedProxy() public view {
        assertEq(referral.referralVersion(), 1, "upgraded proxy reports referral version 1");
        assertEq(IkpkSharesReferral(address(kpkSharesContract)).referralVersion(), 1);
    }

    function testReferralVersionRevertsOnPlainProxy() public {
        KpkShares plain = _deployKpkSharesWithFees(MANAGEMENT_FEE_RATE, REDEMPTION_FEE_RATE, PERFORMANCE_FEE_RATE);
        IkpkSharesReferral probe = IkpkSharesReferral(address(plain));
        vm.expectRevert(); // KpkShares has no fallback: the call reverts with no data
        probe.referralVersion();
    }

    // ============================================================================
    // The Referral Request Behaves Like Any Other Request
    // ============================================================================

    function testReferralRequestApprovedByProcessRequests() public {
        uint256 assets = _usdcAmount(100);
        vm.prank(alice);
        uint256 requestId =
            referral.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), alice, REFERRAL_CODE);
        assertEq(uint8(kpkSharesContract.getRequest(requestId).requestStatus), uint8(IkpkShares.RequestStatus.PENDING));

        uint256 sharesBefore = kpkSharesContract.balanceOf(alice);
        vm.prank(ops);
        uint256[] memory approveRequests = new uint256[](1);
        approveRequests[0] = requestId;
        kpkSharesContract.processRequests(approveRequests, new uint256[](0), address(usdc), SHARES_PRICE);

        assertEq(
            uint8(kpkSharesContract.getRequest(requestId).requestStatus),
            uint8(IkpkShares.RequestStatus.PROCESSED),
            "referral request must be approvable by processRequests"
        );
        assertGt(kpkSharesContract.balanceOf(alice), sharesBefore, "shares minted to the receiver on approval");
    }

    function testFuzzReferralRequestCancellableAfterTtl(bytes32 code) public {
        uint256 assets = _usdcAmount(100);
        vm.prank(alice);
        uint256 requestId =
            referral.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), alice, code);

        // Before the request TTL it is not cancellable, like any other request
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IkpkShares.RequestNotPastTtl.selector));
        kpkSharesContract.cancelSubscription(requestId);

        skip(SUBSCRIPTION_REQUEST_TTL + 1);
        uint256 balanceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        kpkSharesContract.cancelSubscription(requestId);

        assertEq(
            uint8(kpkSharesContract.getRequest(requestId).requestStatus),
            uint8(IkpkShares.RequestStatus.CANCELLED),
            "referral request must be cancellable after the TTL"
        );
        assertEq(usdc.balanceOf(alice), balanceBefore + assets, "assets refunded to the investor");
        assertEq(kpkSharesContract.subscriptionAssets(address(usdc)), 0, "escrow released");
    }

    // ============================================================================
    // Edge Cases
    // ============================================================================

    /// @notice Called on the bare mastercopy (not through a proxy), the self-delegatecall runs against the
    ///         mastercopy's own empty storage: it reverts like `requestSubscription` would there, and moves nothing.
    function testReferralOnMastercopyReverts() public {
        KpkSharesReferral mastercopy = new KpkSharesReferral();
        uint256 assets = _usdcAmount(100);
        vm.prank(alice);
        usdc.approve(address(mastercopy), type(uint256).max);
        uint256 aliceBefore = usdc.balanceOf(alice);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IkpkShares.NotAnApprovedAsset.selector));
        mastercopy.requestSubscriptionWithReferral(assets, _sharesAmount(100), address(usdc), alice, REFERRAL_CODE);

        assertEq(usdc.balanceOf(alice), aliceBefore, "no tokens pulled");
        assertEq(usdc.balanceOf(address(mastercopy)), 0, "mastercopy holds nothing");
        assertEq(mastercopy.requestId(), 0, "no request recorded on the mastercopy");
    }

    /// @notice An empty revert from the deposit token reaches the caller as an empty revert on both paths. A wrapper
    ///         built on OZ `Address` would surface `FailedCall()` here instead.
    function testReferralEmptyRevertMatchesPlainPath() public {
        EmptyRevertToken token = new EmptyRevertToken();
        vm.prank(ops);
        kpkSharesContract.updateAsset(address(token), false, true, true);

        vm.prank(alice);
        (bool plainOk, bytes memory plainErr) = address(kpkSharesContract)
            .call(abi.encodeCall(IkpkShares.requestSubscription, (1e6, 1, address(token), alice)));
        vm.prank(alice);
        (bool referralOk, bytes memory referralErr) = address(kpkSharesContract)
            .call(
                abi.encodeCall(
                    IkpkSharesReferral.requestSubscriptionWithReferral, (1e6, 1, address(token), alice, REFERRAL_CODE)
                )
            );

        assertFalse(plainOk, "plain path must revert");
        assertFalse(referralOk, "referral path must revert");
        assertEq(plainErr.length, 0, "plain path reverts with empty data");
        assertEq(referralErr, plainErr, "referral path must revert with the plain path's data");
    }

    /// @notice A hook-bearing deposit asset that re-enters during the outer `transferFrom` gets its own request; each
    ///         frame emits `SubscriptionReferral` only for the id it created, with its own code.
    function testReentrantReferralKeepsIdsAndCodesPaired() public {
        ReentrantReferralToken token = new ReentrantReferralToken();
        vm.prank(ops);
        kpkSharesContract.updateAsset(address(token), false, true, true);

        uint256 outerAssets = 100e18;
        uint256 innerAssets = 7e18;
        bytes32 outerCode = bytes32("outer");
        bytes32 innerCode = bytes32("inner");
        token.mint(alice, outerAssets);
        vm.prank(alice);
        token.approve(address(kpkSharesContract), type(uint256).max);
        token.arm(IkpkSharesReferral(address(kpkSharesContract)), innerAssets, innerCode);

        uint256 idBefore = kpkSharesContract.requestId();
        vm.recordLogs();
        vm.prank(alice);
        uint256 outerId = referral.requestSubscriptionWithReferral(outerAssets, 1, address(token), alice, outerCode);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        // The inner request completes inside the outer transfer, so it takes the first id.
        uint256 innerId = idBefore + 1;
        assertEq(outerId, idBefore + 2, "outer request created after the re-entrant one");
        assertEq(kpkSharesContract.getRequest(innerId).investor, address(token), "inner investor is the token");
        assertEq(kpkSharesContract.getRequest(innerId).assetAmount, innerAssets);
        assertEq(kpkSharesContract.getRequest(outerId).investor, alice, "outer investor is the caller");
        assertEq(kpkSharesContract.getRequest(outerId).assetAmount, outerAssets);

        uint256 seen;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != SUBSCRIPTION_REFERRAL_TOPIC) continue;
            uint256 id = uint256(logs[i].topics[1]);
            bytes32 code = logs[i].topics[2];
            if (seen == 0) {
                assertEq(id, innerId, "first referral event belongs to the inner request");
                assertEq(code, innerCode, "inner request carries the inner code");
            } else {
                assertEq(id, outerId, "second referral event belongs to the outer request");
                assertEq(code, outerCode, "outer request carries the outer code");
            }
            seen++;
        }
        assertEq(seen, 2, "one referral event per request");
    }

    // ============================================================================
    // Helpers
    // ============================================================================

    function _assertEqualRequests(IkpkShares.UserRequest memory a, IkpkShares.UserRequest memory b) internal pure {
        assertEq(uint8(a.requestType), uint8(b.requestType), "requestType must match");
        assertEq(uint8(a.requestStatus), uint8(b.requestStatus), "requestStatus must match");
        assertEq(a.asset, b.asset, "asset must match");
        assertEq(a.assetAmount, b.assetAmount, "assetAmount must match");
        assertEq(a.sharesAmount, b.sharesAmount, "sharesAmount must match");
        assertEq(a.investor, b.investor, "investor must match");
        assertEq(a.receiver, b.receiver, "receiver must match");
        assertEq(a.timestamp, b.timestamp, "timestamp must match");
        assertEq(a.expiryAt, b.expiryAt, "expiryAt must match");
    }

    /// @notice Returns the index of the single `SubscriptionReferral` log, asserting exactly one was emitted.
    function _referralLogIndex(Vm.Log[] memory logs) internal view returns (uint256 idx) {
        idx = logs.length;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != SUBSCRIPTION_REFERRAL_TOPIC) continue;
            assertEq(idx, logs.length, "exactly one SubscriptionReferral expected");
            idx = i;
        }
        assertTrue(idx < logs.length, "SubscriptionReferral must be emitted");
    }
}
