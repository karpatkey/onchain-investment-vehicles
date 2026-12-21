// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    AggregatorV3Interface
} from "chainlink-brownie-contracts/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {kpkSharesTestBase} from "test/kpkShares.TestBase.sol";
import {KpkShares} from "src/kpkShares.sol";
import {IPerfFeeModule} from "src/FeeModules/IPerfFeeModule.sol";
import {WatermarkFeeBase} from "src/FeeModules/WatermarkFeeBase.sol";
import {WatermarkFee} from "src/FeeModules/WatermarkFee.sol";
import {PostFeeWatermarkFee} from "src/FeeModules/PostFeeWatermarkFee.sol";
import {ExactWatermarkFee} from "src/FeeModules/ExactWatermarkFee.sol";
import {HardHurdleFee} from "src/FeeModules/HardHurdleFee.sol";
import {SoftHurdleFee} from "src/FeeModules/SoftHurdleFee.sol";
import {CatchUpHurdleFee} from "src/FeeModules/CatchUpHurdleFee.sol";
import {PeriodicWatermarkFee} from "src/FeeModules/PeriodicWatermarkFee.sol";
import {NoWatermarkFee} from "src/FeeModules/NoWatermarkFee.sol";
import {BenchmarkFee} from "src/FeeModules/BenchmarkFee.sol";
import {MockFeed} from "test/mocks/MockFeed.sol";

/// @notice The watermark fee variants, driven through KpkShares with honest pricing: every settlement
///         reports NAV / totalSupply(), so a fee minted at one settlement shows up as a lower price at
///         the next. NAV is tracked in 1e18 USD and starts equal to supply (price 1.00).
contract WatermarkFeeVariantsTest is kpkSharesTestBase {
    uint256 constant RATE = 2000; // 20%
    address fund = makeAddr("fund");

    function _fund(IPerfFeeModule module) internal returns (KpkShares k) {
        perfFeeModule = module;
        k = _deployKpkSharesWithFees(0, 0, RATE);
        _createSharesForTestingWithContract(k, alice, _sharesAmount(1000));
    }

    function _priceAt(KpkShares k, uint256 nav) internal view returns (uint256) {
        return nav * 1e8 / k.totalSupply();
    }

    function _settle(KpkShares k, uint256 nav) internal {
        skip(7 hours);
        uint256 price = _priceAt(k, nav);
        vm.prank(ops);
        k.processRequests(new uint256[](0), new uint256[](0), address(usdc), price);
    }

    function _value(KpkShares k, address who, uint256 nav) internal view returns (uint256) {
        return k.balanceOf(who) * nav / k.totalSupply();
    }

    // ── Exact: investors pay the configured rate, the receiver's own holding pays nothing ───────────

    function test_exact_investorsPayConfiguredRate_whileReceiverHoldsShares() public {
        KpkShares k = _fund(new ExactWatermarkFee());
        _createSharesForTestingWithContract(k, feeRecipient, _sharesAmount(500));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00
        uint256 aliceBefore = _value(k, alice, nav);

        nav = nav * 12 / 10;
        _settle(k, nav); // +20%

        uint256 gain = aliceBefore * 2 / 10;
        uint256 expected = aliceBefore + gain - gain * RATE / 10_000;
        assertApproxEqRel(_value(k, alice, nav), expected, 1e10, "alice keeps exactly 80% of her gain");
    }

    function test_hardHurdle_investorsKeepTheHurdleAndPayOnTheExcess() public {
        KpkShares k = _fund(new HardHurdleFee(1000, 0)); // 10% a year
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00
        uint256 aliceBefore = _value(k, alice, nav);

        skip(365 days - 7 hours); // `_settle` adds the last 7 hours: a year after the seed
        nav = nav * 12 / 10;
        _settle(k, nav);

        // 10% kept fee-free, then 80% of the other 10%.
        assertApproxEqRel(_value(k, alice, nav), aliceBefore * 118 / 100, 1e10, "hurdle plus 80% of the excess");
    }

    function test_benchmark_chargesTheOutperformanceThroughKpkShares() public {
        MockFeed feed = new MockFeed();
        feed.set(2000e8, vm.getBlockTimestamp());
        KpkShares k = _fund(new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, 9000, false, 0));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00, benchmark at 2000

        feed.set(2200e8, vm.getBlockTimestamp()); // benchmark +10%
        nav = nav * 12 / 10;
        uint256 supply = k.totalSupply();
        assertEq(_priceAt(k, nav), 1.2e8, "fund +20%");
        _settle(k, nav);

        // 20% of 1.20 - 1.10 is 0.02 per share, which leaves each share at 1.18.
        assertEq(k.balanceOf(feeRecipient), supply * 0.02e8 / 1.18e8, "fee on the outperformance only");
        assertEq(BenchmarkFee(address(perfFeeModule)).benchmarkAtWatermark(address(k)), 2200e8, "B0 moves");
    }

    // ── setPerformanceFeeRate re-sends the pre-fee price of the last settlement ──────────────────────

    function test_rateChangeAfterACharge_mintsNothing() public {
        MockFeed feed = new MockFeed();
        feed.set(2000e8, vm.getBlockTimestamp()); // a fixed level, fresh for the whole loop
        IPerfFeeModule[9] memory modules = [
            IPerfFeeModule(new WatermarkFee()),
            IPerfFeeModule(new PostFeeWatermarkFee()),
            IPerfFeeModule(new ExactWatermarkFee()),
            IPerfFeeModule(new PeriodicWatermarkFee(0)),
            IPerfFeeModule(new HardHurdleFee(1000, 0)),
            IPerfFeeModule(new SoftHurdleFee(1000, 0)),
            IPerfFeeModule(new CatchUpHurdleFee(1000, 10_000, 0)),
            IPerfFeeModule(new NoWatermarkFee(0)),
            IPerfFeeModule(new BenchmarkFee(AggregatorV3Interface(address(feed)), 30 days, 9000, false, 0))
        ];
        for (uint256 i; i < modules.length; i++) {
            KpkShares k = _fund(modules[i]);
            uint256 nav = k.totalSupply();
            _settle(k, nav);
            nav = nav * 12 / 10;
            _settle(k, nav);
            uint256 charged = k.balanceOf(feeRecipient);
            assertGt(charged, 0, "the +20% settlement charges a fee");

            vm.prank(admin);
            k.setPerformanceFeeRate(1500, address(usdc)); // NAV unchanged since that settlement
            assertEq(k.balanceOf(feeRecipient), charged, "a rate change after a charge mints nothing");
        }
    }

    function test_periodic_rateRaisedMidPeriod_chargesTheOldRate() public {
        perfFeeModule = new PeriodicWatermarkFee(365 days);
        KpkShares k = _deployKpkSharesWithFees(0, 0, 500); // 5%
        _createSharesForTestingWithContract(k, alice, _sharesAmount(1000));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00 under 5%
        skip(330 days);
        nav = nav * 11 / 10;
        _settle(k, nav); // +10%, mid-period: nothing charged
        vm.prank(admin);
        k.setPerformanceFeeRate(2000, address(usdc)); // KpkShares' charge at 5% is a no-op mid-period

        skip(40 days);
        uint256 price = _priceAt(k, nav);
        uint256 supply = k.totalSupply();
        _settle(k, nav); // period over
        uint256 scaledFee = (price - 1e8) * 500;
        assertEq(k.balanceOf(feeRecipient), scaledFee * supply / (price * 10_000 - scaledFee), "charged at 5%, not 20%");
    }

    function test_periodic_raiseRightAfterACharge_chargesTheOldRate() public {
        perfFeeModule = new PeriodicWatermarkFee(365 days);
        KpkShares k = _deployKpkSharesWithFees(0, 0, 500); // 5%
        _createSharesForTestingWithContract(k, alice, _sharesAmount(1000));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00 under 5%
        skip(365 days);
        nav = nav * 11 / 10;
        _settle(k, nav); // period due: charged at 5%, and the next period begins under 5%
        vm.prank(admin);
        k.setPerformanceFeeRate(2000, address(usdc)); // re-sends that settlement's price: skipped as a repeat

        skip(366 days);
        nav = nav * 12 / 10;
        uint256 price = _priceAt(k, nav);
        uint256 supply = k.totalSupply();
        uint256 watermark = WatermarkFeeBase(address(perfFeeModule)).highWatermark(address(k));
        uint256 before = k.balanceOf(feeRecipient);
        _settle(k, nav);
        uint256 scaledFee = (price - watermark) * 500;
        assertEq(
            k.balanceOf(feeRecipient) - before,
            scaledFee * supply / (price * 10_000 - scaledFee),
            "the period that began under 5% is charged at 5%"
        );
    }

    function test_periodic_raiseWithAStaleSettledPrice_chargesTheOldRate() public {
        perfFeeModule = new PeriodicWatermarkFee(365 days);
        KpkShares k = _deployKpkSharesWithFees(0, 0, 500); // 5%
        _createSharesForTestingWithContract(k, alice, _sharesAmount(1000));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00 under 5%
        skip(30 days);
        nav = nav * 98 / 100;
        _settle(k, nav); // 0.98, below the watermark
        nav = nav * 110 / 98; // the fund then reaches 1.10 with no settlement
        vm.prank(admin);
        k.setPerformanceFeeRate(2000, address(usdc)); // re-sends the stale 0.98 with the outgoing 5%

        skip(366 days);
        uint256 price = _priceAt(k, nav);
        uint256 supply = k.totalSupply();
        uint256 watermark = WatermarkFeeBase(address(perfFeeModule)).highWatermark(address(k));
        uint256 before = k.balanceOf(feeRecipient);
        _settle(k, nav);
        uint256 scaledFee = (price - watermark) * 500;
        assertEq(
            k.balanceOf(feeRecipient) - before,
            scaledFee * supply / (price * 10_000 - scaledFee),
            "a gain made under 5% is charged at 5%"
        );
    }

    function test_periodic_twoRateChangesBeforeASettlement_chargeTheLowerRate() public {
        perfFeeModule = new PeriodicWatermarkFee(365 days);
        KpkShares k = _deployKpkSharesWithFees(0, 0, 500); // 5%
        _createSharesForTestingWithContract(k, alice, _sharesAmount(1000));
        uint256 nav = k.totalSupply();
        _settle(k, nav); // seed at 1.00 under 5%
        skip(363 days);
        nav = nav * 110 / 100;
        uint256 stale = _priceAt(k, nav);
        _settle(k, nav); // 1.10, mid-period: nothing charged
        nav = nav * 120 / 110; // the fund then reaches 1.20 under 5%, with no settlement
        vm.prank(admin);
        k.setPerformanceFeeRate(1000, address(usdc)); // mid-period: records the outgoing 5%
        skip(2 days);
        vm.prank(admin);
        k.setPerformanceFeeRate(2000, address(usdc)); // period due: charges on the stale 1.10, passing the outgoing 10%
        uint256 watermark = WatermarkFeeBase(address(perfFeeModule)).highWatermark(address(k));
        assertEq(watermark, stale - (stale - 1e8) * 500 / 10_000, "the second rate-change call charged 1.00 -> 1.10");

        skip(366 days);
        uint256 price = _priceAt(k, nav);
        uint256 supply = k.totalSupply();
        uint256 before = k.balanceOf(feeRecipient);
        _settle(k, nav);
        uint256 scaledFee = (price - watermark) * 500;
        assertEq(
            k.balanceOf(feeRecipient) - before,
            scaledFee * supply / (price * 10_000 - scaledFee),
            "the 1.10 -> 1.20 gain the stale price did not show was made under 5%"
        );
    }

    function testFuzz_exact_eachShareGivesUpFeePctOfGain(
        uint256 seed,
        uint256 supply,
        uint256 netSupply,
        uint256 gainBps,
        uint256 feePct
    ) public {
        seed = bound(seed, 1e6, 1e14); // 0.01 to 1,000,000 per share
        supply = bound(supply, 1e18, 1e30);
        netSupply = bound(netSupply, 1, supply);
        gainBps = bound(gainBps, 1, 3000); // KpkShares' MAX_PRICE_DEVIATION_BPS
        feePct = bound(feePct, 1, 2000); // KpkShares' MAX_FEE_RATE
        ExactWatermarkFee module = new ExactWatermarkFee();
        vm.mockCall(fund, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(supply));

        uint256 price = seed * (10_000 + gainBps) / 10_000;
        vm.startPrank(fund);
        module.calculatePerformanceFee(seed, 0, feePct, netSupply);
        uint256 fee = module.calculatePerformanceFee(price, 0, feePct, netSupply);
        vm.stopPrank();

        uint256 postFeePrice = price * supply / (supply + fee);
        assertApproxEqAbs(price - postFeePrice, (price - seed) * feePct / 10_000, 1, "per-share fee");
        assertLe(postFeePrice, module.highWatermark(fund), "unchanged NAV is not a new high");
    }

    function test_exact_feeRoundingToZeroSharesMovesTheWatermarkToThePrice() public {
        ExactWatermarkFee module = new ExactWatermarkFee();
        vm.mockCall(fund, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(uint256(1))); // one unit
        vm.startPrank(fund);
        module.calculatePerformanceFee(1e8, 0, RATE, 1);
        // 0.04 per share, but 0.04e8 * 1 / (1.2e8 - 0.04e8) shares rounds to 0.
        assertEq(module.calculatePerformanceFee(1.2e8, 0, RATE, 1), 0, "no shares minted");
        vm.stopPrank();
        assertEq(module.highWatermark(fund), 1.2e8, "nothing minted, so the price is the post-fee price");
    }

    function test_postFee_watermarkRoundsUp() public {
        PostFeeWatermarkFee module = new PostFeeWatermarkFee();
        vm.mockCall(fund, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(uint256(1000e18)));
        vm.startPrank(fund);
        module.calculatePerformanceFee(1e8, 0, RATE, 1000e18);
        // Profit 1000e18 * 0.2 / 1.2 = 166666666666666666666 shares, floored; 20% of it, floored.
        assertEq(module.calculatePerformanceFee(1.2e8, 0, RATE, 1000e18), 33333333333333333333, "fee shares");
        vm.stopPrank();
        // 1.2e8 * 1000e18 / (1000e18 + 33333333333333333333) = 116129032.26, rounded up.
        assertEq(module.highWatermark(fund), 116129033, "post-fee watermark");
    }

    // ── Post-fee watermark: a rise from the post-fee price is charged ──────────────────────────────

    function test_postFeeVariants_chargeRiseThatStaysBelowPreviousPreFeePrice() public {
        IPerfFeeModule[2] memory modules =
            [IPerfFeeModule(new PostFeeWatermarkFee()), IPerfFeeModule(new ExactWatermarkFee())];
        for (uint256 i; i < modules.length; i++) {
            KpkShares k = _fund(modules[i]);
            uint256 nav = k.totalSupply();
            _settle(k, nav); // seed at 1.00
            nav = nav * 12 / 10;
            _settle(k, nav); // fee charged at a pre-fee price of 1.20

            nav = nav * 102 / 100;
            assertLt(_priceAt(k, nav), 1.2e8, "still below the previous pre-fee price");
            uint256 before = k.balanceOf(feeRecipient);
            _settle(k, nav);
            assertGt(k.balanceOf(feeRecipient), before, "the +2% NAV gain is charged");
        }
    }

    function test_allVariants_noFeeWhenNavUnchangedAfterAFee() public {
        IPerfFeeModule[3] memory modules = [
            IPerfFeeModule(new WatermarkFee()),
            IPerfFeeModule(new PostFeeWatermarkFee()),
            IPerfFeeModule(new ExactWatermarkFee())
        ];
        for (uint256 i; i < modules.length; i++) {
            KpkShares k = _fund(modules[i]);
            uint256 nav = k.totalSupply();
            _settle(k, nav);
            nav = nav * 12 / 10;
            _settle(k, nav);
            uint256 charged = k.balanceOf(feeRecipient);
            assertGt(charged, 0, "a fee was charged");

            _settle(k, nav); // same NAV, priced over the post-fee supply
            assertEq(k.balanceOf(feeRecipient), charged, "no fee without a gain");
        }
    }

    // ── An emptied fund must not revert settlement ─────────────────────────────────────────────────

    function test_postFeeVariants_zeroSupplyChargesNothing() public {
        IPerfFeeModule[2] memory modules =
            [IPerfFeeModule(new PostFeeWatermarkFee()), IPerfFeeModule(new ExactWatermarkFee())];
        vm.mockCall(fund, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(uint256(0)));
        for (uint256 i; i < modules.length; i++) {
            vm.startPrank(fund);
            modules[i].calculatePerformanceFee(1e8, 0, RATE, 0);
            assertEq(modules[i].calculatePerformanceFee(1.2e8, 0, RATE, 0), 0, "no shares, no fee");
            vm.stopPrank();
            assertEq(WatermarkFeeBase(address(modules[i])).highWatermark(fund), 1.2e8, "price unchanged by a mint");
        }
    }
}
