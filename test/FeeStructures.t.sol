// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    AggregatorV3Interface
} from "chainlink-brownie-contracts/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {WatermarkFeeBase} from "src/FeeModules/WatermarkFeeBase.sol";
import {ExactWatermarkFee} from "src/FeeModules/ExactWatermarkFee.sol";
import {PostFeeWatermarkFee} from "src/FeeModules/PostFeeWatermarkFee.sol";
import {PeriodicWatermarkFee} from "src/FeeModules/PeriodicWatermarkFee.sol";
import {HurdleFee} from "src/FeeModules/HurdleFee.sol";
import {HardHurdleFee} from "src/FeeModules/HardHurdleFee.sol";
import {SoftHurdleFee} from "src/FeeModules/SoftHurdleFee.sol";
import {CatchUpHurdleFee} from "src/FeeModules/CatchUpHurdleFee.sol";
import {NoWatermarkFee} from "src/FeeModules/NoWatermarkFee.sol";
import {BenchmarkFee} from "src/FeeModules/BenchmarkFee.sol";
import {MockFeed} from "test/mocks/MockFeed.sol";

/// Answers `latestRoundData` with one word instead of five, which a `try`/`catch` cannot absorb.
contract ShortReplyFeed {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 32)
        }
    }
}

/// Answers with five well-formed words except round ids too wide for `uint80`, which `abi.decode` would reject.
contract WideRoundIdFeed {
    function decimals() external pure returns (uint8) {
        return 8;
    }

    fallback() external {
        bytes memory reply =
            abi.encode(uint256(1) << 100, int256(2000e8), block.timestamp, block.timestamp, uint256(1) << 100);
        assembly {
            return(add(reply, 32), mload(reply))
        }
    }
}

/// Never returns: spends whatever gas it is given.
contract GasBurnerFeed {
    fallback() external {
        while (true) {}
    }
}

/// Answers `latestRoundData` normally, then spends whatever gas `decimals()` is given.
contract DecimalsBurnerFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, 2000e8, block.timestamp, block.timestamp, 1);
    }

    function decimals() external pure returns (uint8) {
        while (true) {}
        return 8;
    }
}

/// Answers `latestRoundData` with only the first four of the five words, all well-formed, and `decimals()`
/// correctly, so only the reply-length check can reject it.
contract FourWordFeed {
    function decimals() external pure returns (uint8) {
        return 8;
    }

    fallback() external {
        bytes memory reply = abi.encode(uint256(1), int256(2000e8), block.timestamp, block.timestamp);
        assembly {
            return(add(reply, 32), mload(reply))
        }
    }
}

/// @notice The non-watermark fee structures, called directly as a fund whose 1,000 shares all belong to
///         investors. Every module here sizes fees exactly, so a per-share fee `a` at price P mints
///         a * S / (P - a) shares and leaves the watermark at P - a; the tests state `a` by hand. The one
///         exception is the post-fee watermark rounding check, which drives `PostFeeWatermarkFee` (sized as in
///         `WatermarkFee`) and states its numbers in full.
contract FeeStructuresTest is Test {
    uint256 constant S = 1000e18;
    uint256 constant RATE = 2000; // 20%
    uint256 constant HURDLE = 1000; // 10% a year
    uint256 constant FALL = 9000; // benchmark floor at 10% of B0, below every reading the tests do not mean to clamp
    address fund = makeAddr("fund");

    function setUp() public {
        vm.mockCall(fund, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(S));
    }

    function _call(WatermarkFeeBase module, uint256 price) internal returns (uint256) {
        vm.prank(fund);
        return module.calculatePerformanceFee(price, 0, RATE, S);
    }

    function _callAt(WatermarkFeeBase module, uint256 price, uint256 rate) internal returns (uint256) {
        vm.prank(fund);
        return module.calculatePerformanceFee(price, 0, rate, S);
    }

    /// Asserts a charge of `a` per share at `price`.
    function _assertCharged(WatermarkFeeBase module, uint256 price, uint256 a, uint256 fee) internal view {
        assertEq(fee, S * a / (price - a), "fee shares");
        assertEq(module.highWatermark(fund), price - a, "watermark at the post-fee price");
    }

    function _assertUntouched(WatermarkFeeBase module, uint256 fee, uint256 watermark) internal view {
        assertEq(fee, 0, "no fee");
        assertEq(module.highWatermark(fund), watermark, "watermark unchanged");
    }

    // ── Shared guards ──────────────────────────────────────────────────────────────────────────────

    function test_zeroPrice_neitherSeedsNorResets() public {
        NoWatermarkFee m = new NoWatermarkFee(0);
        vm.recordLogs();
        assertEq(_call(m, 0), 0);
        assertEq(vm.getRecordedLogs().length, 0, "no seeding event at price 0");
        assertEq(m.watermarkSetAt(fund), 0, "period clock not started");

        _call(m, 1e8);
        _assertUntouched(m, _call(m, 0), 1e8); // a seeded reference does not fall to the 'unseeded' 0
    }

    function test_zeroPrice_afterAChargeKeepsTheReference() public {
        NoWatermarkFee m = new NoWatermarkFee(0);
        _call(m, 1e8);
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8));
        vm.recordLogs();
        _assertUntouched(m, _call(m, 0), 1.16e8); // not a fall to 0, which would reset the reference
        assertEq(vm.getRecordedLogs().length, 0, "nothing emitted at price 0");
        _assertCharged(m, 1.3e8, 0.028e8, _call(m, 1.3e8)); // 20% of 1.30 - 1.16, the old reference
    }

    function test_repeatOfTheLastChargedPriceIsSkipped() public {
        ExactWatermarkFee m = new ExactWatermarkFee();
        _call(m, 1e8);
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8));
        _assertUntouched(m, _call(m, 1.2e8), 1.16e8); // the pre-fee price again, as setPerformanceFeeRate sends it
        _assertCharged(m, 1.21e8, 0.01e8, _call(m, 1.21e8)); // any other price is charged as usual
    }

    // ── Hard hurdle ─────────────────────────────────────────────────────────────────────────────────

    function test_hardHurdle_chargesOnlyTheGainAboveTheHurdle() public {
        HardHurdleFee m = new HardHurdleFee(HURDLE, 0);
        _call(m, 1e8);
        skip(365 days);
        _assertCharged(m, 1.2e8, 0.02e8, _call(m, 1.2e8)); // 20% of 1.20 - 1.10
    }

    function test_hardHurdle_keepsGrowingWhileBelowIt() public {
        HardHurdleFee m = new HardHurdleFee(HURDLE, 0);
        _call(m, 1e8);
        skip(365 days);
        _assertUntouched(m, _call(m, 1.1e8), 1e8); // exactly at the hurdle
        skip(365 days);
        _assertUntouched(m, _call(m, 1.15e8), 1e8); // two years in, the hurdle is 1.20
        _assertCharged(m, 1.25e8, 0.01e8, _call(m, 1.25e8)); // 20% of 1.25 - 1.20
    }

    function test_hardHurdle_shortPeriodDoesNotKeepTheYearlyHurdle() public {
        HardHurdleFee m = new HardHurdleFee(500, 0); // 5% a year, period 0
        _call(m, 1e8);
        skip(1 days);
        // The hurdle a day in: 1e8 * 5% / 365 = 13698.6, rounded up, so 1.00013699. The fee is 20% of
        // 1.06 - 1.00013699 = 0.011972602 per share; the watermark drops by that, floored, to 1.0480274.
        uint256 fee = _call(m, 1.06e8);
        assertEq(fee, 11423939892075226071, "fee shares: 11972602000 * S / (1.06e12 - 11972602000)");
        assertEq(m.highWatermark(fund), 1.0480274e8, "watermark at the post-fee price");
        uint256 investorsPrice = 1.06e8 * S / (S + fee); // NAV unchanged, over the supply the fee grew
        assertEq(investorsPrice, 1.04802739e8, "investors keep 4.80%, below a 5% hurdle");

        // A year on, the hurdle is measured from the post-fee watermark: 1.0480274 * 1.05 = 1.10042877.
        skip(365 days);
        _assertUntouched(m, _call(m, 1.10042877e8), 1.0480274e8);
        assertGt(_call(m, 1.10042878e8), 0, "one unit above the year-on hurdle is charged");
    }

    // ── Post-fee watermark rounding ────────────────────────────────────────────────────────────────

    function test_postFee_watermarkRoundsUp() public {
        PostFeeWatermarkFee m = new PostFeeWatermarkFee();
        _call(m, 1e8);
        // Profit S * 0.2 / 1.2 = 166666666666666666666 shares, floored; 20% of it, floored.
        assertEq(_call(m, 1.2e8), 33333333333333333333, "fee shares");
        // 1.2e8 * S / (S + 33333333333333333333) = 116129032.26, rounded up.
        assertEq(m.highWatermark(fund), 116129033, "post-fee watermark");
    }

    // ── Hurdle bounds and rounding ─────────────────────────────────────────────────────────────────

    function test_hurdle_roundsUpInInvestorsFavour() public {
        HardHurdleFee m = new HardHurdleFee(HURDLE, 0);
        _call(m, 1e8);
        skip(1 days);
        // 1e8 * 10% / 365 = 27397.26, rounded up: the hurdle is 1.00027398.
        _assertUntouched(m, _call(m, 1.00027398e8), 1e8);
        assertGt(_call(m, 1.00027399e8), 0, "one unit above the hurdle is charged");
    }

    function test_hurdle_rejectsAHurdleAboveOneHundredPercent() public {
        vm.expectRevert(HurdleFee.InvalidHurdle.selector);
        new HardHurdleFee(10_001, 0);
        assertEq(new HardHurdleFee(10_000, 0).hurdleBps(), 10_000);
    }

    // ── Soft hurdle ─────────────────────────────────────────────────────────────────────────────────

    function test_softHurdle_chargesTheWholeGainOnceCleared() public {
        SoftHurdleFee m = new SoftHurdleFee(HURDLE, 0);
        _call(m, 1e8);
        skip(365 days);
        _assertUntouched(m, _call(m, 1.09e8), 1e8);
        _assertCharged(m, 1.12e8, 0.024e8, _call(m, 1.12e8)); // 20% of 1.12 - 1.00, not of 1.12 - 1.10
    }

    function test_softHurdle_priceAtTheHurdleChargesNothing() public {
        SoftHurdleFee m = new SoftHurdleFee(HURDLE, 0);
        _call(m, 1e8);
        skip(365 days);
        _assertUntouched(m, _call(m, 1.1e8), 1e8); // exactly at the hurdle
        // One unit above it, 20% of the whole 0.10000001 gain: 0.020000002 per share.
        assertEq(
            _call(m, 1.1e8 + 1), 18518520233196146420, "fee shares: 20000002000 * S / (1100000010000 - 20000002000)"
        );
        assertEq(m.highWatermark(fund), 1.08e8 + 1, "watermark at 1.10000001 - 0.02");
    }

    // ── Catch-up ────────────────────────────────────────────────────────────────────────────────────

    function test_catchUp_takesTheExcessUntilTheFullRateIsReached() public {
        CatchUpHurdleFee m = new CatchUpHurdleFee(HURDLE, 10_000, 0);
        _call(m, 1e8);
        skip(365 days);
        _assertUntouched(m, _call(m, 1.09e8), 1e8);
        // 1.12: all 0.02 above the hurdle, which is still below 20% of the 0.12 gain.
        _assertCharged(m, 1.12e8, 0.02e8, _call(m, 1.12e8));
    }

    function test_catchUp_settlesAtTheFullRateAboveTheCatchUp() public {
        CatchUpHurdleFee m = new CatchUpHurdleFee(HURDLE, 10_000, 0);
        _call(m, 1e8);
        skip(365 days);
        // 1.20: 0.10 above the hurdle exceeds 20% of the 0.20 gain, so the fee is 0.04.
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8));
    }

    function test_catchUp_rejectsAShareOutsideMinCatchUpToTenThousand() public {
        vm.expectRevert(CatchUpHurdleFee.InvalidCatchUp.selector);
        new CatchUpHurdleFee(HURDLE, 0, 0);
        vm.expectRevert(CatchUpHurdleFee.InvalidCatchUp.selector);
        new CatchUpHurdleFee(HURDLE, 2000, 0); // KpkShares' MAX_FEE_RATE: the catch-up would never reach it
        vm.expectRevert(CatchUpHurdleFee.InvalidCatchUp.selector);
        new CatchUpHurdleFee(HURDLE, 10_001, 0);
        assertEq(new CatchUpHurdleFee(HURDLE, 2001, 0).catchUpBps(), 2001);
    }

    function test_catchUp_partialShareTakesThatShareOfTheExcess() public {
        CatchUpHurdleFee m = new CatchUpHurdleFee(HURDLE, 5000, 0);
        _call(m, 1e8);
        skip(365 days);
        // 1.12: half of the 0.02 above the hurdle, which is below 20% of the 0.12 gain.
        _assertCharged(m, 1.12e8, 0.01e8, _call(m, 1.12e8));
    }

    // ── Crystallization period ─────────────────────────────────────────────────────────────────────

    function test_periodic_chargesAtMostOncePerPeriod() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _call(m, 1e8);
        skip(200 days);
        _assertUntouched(m, _call(m, 1.2e8), 1e8);
        skip(165 days);
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8));
        skip(1 days);
        _assertUntouched(m, _call(m, 1.3e8), 1.16e8); // next period has only just started
    }

    function test_periodic_rejectsAPeriodAboveTwoYears() public {
        vm.expectRevert(PeriodicWatermarkFee.InvalidPeriod.selector);
        new PeriodicWatermarkFee(730 days + 1);
        assertEq(new PeriodicWatermarkFee(730 days).crystallizationPeriod(), 730 days);
    }

    function test_periodic_cutThenRaiseChargesTheLowestRate() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _callAt(m, 1e8, 500); // seed under 5%
        skip(10 days);
        _callAt(m, 1e8, 500);
        skip(10 days);
        _callAt(m, 1.05e8, 200); // cut to 2%
        skip(100 days);
        _callAt(m, 1.1e8, 2000); // raised to 20%
        skip(250 days);
        _assertCharged(m, 1.2e8, 0.004e8, _callAt(m, 1.2e8, 2000)); // 2% of the 0.20 gain
    }

    function test_periodic_cutBelowTheWatermarkLastsAnotherPeriod() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(90 days);
        _callAt(m, 1e8, 2000);
        skip(20 days);
        _callAt(m, 0.95e8, 100); // cut to 1% while below the watermark
        skip(10 days);
        _callAt(m, 0.95e8, 2000); // raised back, still below it
        skip(300 days);
        _assertCharged(m, 1.3e8, 0.003e8, _callAt(m, 1.3e8, 2000)); // still 1%: only a watermark move restarts it
        skip(91 days);
        _assertCharged(m, 1.4e8, 0.00103e8, _callAt(m, 1.4e8, 2000)); // 1% again: the previous period's rate
        skip(91 days);
        _assertCharged(m, 1.5e8, 0.020206e8, _callAt(m, 1.5e8, 2000)); // 20% of 1.50 - 1.39897
    }

    function test_periodic_raiseByAChargingRateChangeCallWaitsThreeCharges() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _callAt(m, 1e8, 500);
        skip(366 days);
        // KpkShares' rate-change call: outgoing 5%, period due, so it charges and begins the next period at 5%.
        _assertCharged(m, 1.1e8, 0.005e8, _callAt(m, 1.1e8, 500));
        skip(1 hours);
        _callAt(m, 1.098e8, 2000); // the first settlement under the new 20%, above the watermark
        skip(366 days);
        _assertCharged(m, 1.3e8, 0.01025e8, _callAt(m, 1.3e8, 2000)); // 5% of 1.30 - 1.095
        skip(366 days);
        _assertCharged(m, 1.4e8, 0.0055125e8, _callAt(m, 1.4e8, 2000)); // 5%: the previous period began under it
        skip(366 days);
        _assertCharged(m, 1.5e8, 0.0211025e8, _callAt(m, 1.5e8, 2000)); // 20% of 1.50 - 1.3944875
    }

    function test_periodic_cutByAChargingRateChangeCallAppliesNextPeriod() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _callAt(m, 1e8, 2000);
        skip(366 days);
        // KpkShares' rate-change call: outgoing 20%, period due, so it charges the due period at 20%.
        _assertCharged(m, 1.1e8, 0.02e8, _callAt(m, 1.1e8, 2000));
        skip(1 hours);
        _callAt(m, 1.09e8, 500); // the first settlement under the new 5%
        skip(366 days);
        _assertCharged(m, 1.3e8, 0.011e8, _callAt(m, 1.3e8, 500)); // 5% of 1.30 - 1.08
    }

    function test_periodic_settlementPricedBeforeARaiseKeepsTheOldRate() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(30 days);
        _callAt(m, 1e8, 1000); // seed under 10%
        skip(31 days);
        _assertUntouched(m, _callAt(m, 1e8, 1000), 1e8); // the raise to 20%: outgoing 10%, nothing to charge
        // A settlement priced at 1.10 before the raise executes after it, under 20%, with the fund already higher.
        _assertCharged(m, 1.1e8, 0.01e8, _callAt(m, 1.1e8, 2000)); // 10% of 1.10 - 1.00
        skip(31 days);
        _assertCharged(m, 1.2e8, 0.011e8, _callAt(m, 1.2e8, 2000)); // still 10%: the price lagged gains made under it
        skip(31 days);
        _assertCharged(m, 1.3e8, 0.0222e8, _callAt(m, 1.3e8, 2000)); // 20% of 1.30 - 1.189
    }

    function test_periodic_skippedRepeatStillRecordsItsRate() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _callAt(m, 1e8, 2000);
        skip(366 days);
        _assertCharged(m, 1.1e8, 0.02e8, _callAt(m, 1.1e8, 2000));
        // A cut to 5% and a raise back before the next settlement: each rate-change call re-sends 1.10, a repeat.
        _assertUntouched(m, _callAt(m, 1.1e8, 2000), 1.08e8);
        _assertUntouched(m, _callAt(m, 1.1e8, 500), 1.08e8); // skipped, but 5% is recorded
        skip(366 days);
        _assertCharged(m, 1.3e8, 0.011e8, _callAt(m, 1.3e8, 2000)); // 5% of 1.30 - 1.08
    }

    function test_periodic_seedRecordsItsRate() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(365 days);
        _callAt(m, 1e8, 500); // seeded under 5%
        skip(366 days);
        _assertCharged(m, 1.1e8, 0.005e8, _callAt(m, 1.1e8, 2000)); // the period began under 5%
    }

    function test_periodic_zeroPeriodRaiseWaitsTwoCharges() public {
        PeriodicWatermarkFee m = new PeriodicWatermarkFee(0);
        _callAt(m, 1e8, 500);
        _callAt(m, 0.9e8, 500); // below the watermark: nothing to charge
        _assertCharged(m, 1.2e8, 0.01e8, _callAt(m, 1.2e8, 2000)); // 5%: the period began under 5%
        _assertCharged(m, 1.3e8, 0.0055e8, _callAt(m, 1.3e8, 2000)); // 5%: the previous period's rate
        _assertCharged(m, 1.4e8, 0.0211e8, _callAt(m, 1.4e8, 2000)); // 20% of 1.40 - 1.2945
    }

    // ── No watermark ───────────────────────────────────────────────────────────────────────────────

    function test_noWatermark_repeatAfterAResetIsCharged() public {
        NoWatermarkFee m = new NoWatermarkFee(0);
        _call(m, 1e8);
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8));
        _call(m, 1e8); // a fall resets the reference to 1.00
        _assertCharged(m, 1.2e8, 0.04e8, _call(m, 1.2e8)); // the same price is now a real 0.20 gain
    }

    function test_noWatermark_chargesTheRecoveryOfALoss() public {
        NoWatermarkFee m = new NoWatermarkFee(0);
        ExactWatermarkFee w = new ExactWatermarkFee();
        _call(m, 1e8);
        _call(w, 1e8);

        assertEq(_call(m, 0.9e8), 0, "no fee on a fall");
        assertEq(m.highWatermark(fund), 0.9e8, "reference follows the price down");
        _assertUntouched(w, _call(w, 0.9e8), 1e8);

        _assertCharged(m, 1e8, 0.02e8, _call(m, 1e8)); // 20% of the 0.10 recovery
        _assertUntouched(w, _call(w, 1e8), 1e8); // a watermark charges nothing back at 1.00
    }

    // ── Benchmark ──────────────────────────────────────────────────────────────────────────────────

    function _benchmark(bool requireAbsoluteGain) internal returns (BenchmarkFee m, MockFeed feed) {
        return _benchmark(requireAbsoluteGain, FALL);
    }

    /// Seeds at 1.00 with the benchmark at 2000e8.
    function _benchmark(bool requireAbsoluteGain, uint256 fall) internal returns (BenchmarkFee m, MockFeed feed) {
        feed = new MockFeed();
        feed.set(2000e8, vm.getBlockTimestamp());
        m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, fall, requireAbsoluteGain, 0);
        _call(m, 1e8);
    }

    function test_benchmark_chargesOnlyTheOutperformance() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.set(2200e8, vm.getBlockTimestamp()); // benchmark +10%
        _assertCharged(m, 1.2e8, 0.02e8, _call(m, 1.2e8)); // 20% of 1.20 - 1.10
        assertEq(m.benchmarkAtWatermark(fund), 2200e8, "benchmark level moves with the watermark");
    }

    function test_benchmark_relativeChargesALoss_absoluteDoesNot() public {
        (BenchmarkFee relative, MockFeed feed) = _benchmark(false);
        feed.set(1600e8, vm.getBlockTimestamp()); // benchmark -20%, fund -10%
        _assertCharged(relative, 0.9e8, 0.02e8, _call(relative, 0.9e8));

        (BenchmarkFee absolute, MockFeed feed2) = _benchmark(true);
        feed2.set(1600e8, vm.getBlockTimestamp());
        _assertUntouched(absolute, _call(absolute, 0.9e8), 1e8);
    }

    function test_benchmark_absoluteChargesOnlyAboveBothThresholds() public {
        (BenchmarkFee down, MockFeed feed) = _benchmark(true);
        feed.set(1600e8, vm.getBlockTimestamp()); // benchmark -20%: the watermark is the higher threshold
        _assertCharged(down, 1.05e8, 0.01e8, _call(down, 1.05e8)); // 20% of 1.05 - 1.00, not of 1.05 - 0.80

        (BenchmarkFee up, MockFeed feed2) = _benchmark(true);
        feed2.set(2400e8, vm.getBlockTimestamp()); // benchmark +20%, fund +10%: trails the benchmark
        _assertUntouched(up, _call(up, 1.1e8), 1e8);
    }

    function test_benchmark_underperformanceIsMadeUpBeforeTheNextFee() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.set(2400e8, vm.getBlockTimestamp()); // benchmark +20%, fund +10%
        _assertUntouched(m, _call(m, 1.1e8), 1e8);
        _assertCharged(m, 1.25e8, 0.01e8, _call(m, 1.25e8)); // only 1.25 - 1.20 counts
    }

    function test_benchmark_unusableFeedDefersInsteadOfReverting() public {
        MockFeed feed = new MockFeed();
        feed.set(2000e8, vm.getBlockTimestamp());
        skip(2 days);
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, FALL, false, 0);
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkDeferred(fund);
        assertEq(_call(m, 1e8), 0);
        assertEq(m.highWatermark(fund), 0, "stale feed: not seeded");

        feed.set(2000e8, vm.getBlockTimestamp());
        _call(m, 1e8);
        assertEq(m.highWatermark(fund), 1e8, "fresh feed: seeded");

        feed.set(2000e8, vm.getBlockTimestamp() - 2 days);
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkDeferred(fund);
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
        feed.set(0, vm.getBlockTimestamp());
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
        feed.setDown(true);
        _assertUntouched(m, _call(m, 1.5e8), 1e8);

        feed.setDown(false);
        feed.set(2000e8, vm.getBlockTimestamp());
        _assertCharged(m, 1.5e8, 0.1e8, _call(m, 1.5e8)); // the deferred gain is still charged
    }

    function test_benchmark_readingExactlyMaxStalenessOldIsUsable() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        skip(2 days);
        feed.set(2000e8, vm.getBlockTimestamp() - 1 days - 1);
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkDeferred(fund);
        _assertUntouched(m, _call(m, 1.5e8), 1e8); // a second older than maxStaleness: deferred
        feed.set(2000e8, vm.getBlockTimestamp() - 1 days);
        _assertCharged(m, 1.5e8, 0.1e8, _call(m, 1.5e8)); // exactly maxStaleness old: usable
    }

    function test_benchmark_answerUpToInt128MaxIsUsable() public {
        MockFeed feed = new MockFeed();
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, FALL, false, 0);
        feed.set(int256(type(int128).max) + 1, vm.getBlockTimestamp());
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkDeferred(fund);
        assertEq(_call(m, 1e8), 0);
        assertEq(m.highWatermark(fund), 0, "above type(int128).max: not seeded");

        feed.set(type(int128).max, vm.getBlockTimestamp());
        _call(m, 1e8);
        assertEq(m.benchmarkAtWatermark(fund), uint256(uint128(type(int128).max)), "type(int128).max: seeded");
        _assertCharged(m, 1.5e8, 0.1e8, _call(m, 1.5e8)); // watermark * level still fits in 256 bits
    }

    function test_benchmark_thresholdRoundsUp() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.set(2000e8 + 1, vm.getBlockTimestamp()); // threshold 1e8 * (2000e8 + 1) / 2000e8, rounded up to 1e8 + 1
        _assertUntouched(m, _call(m, 1e8 + 1), 1e8);
        assertGt(_call(m, 1e8 + 2), 0, "one unit above the threshold is charged");
    }

    function test_benchmark_badLowReadingIsRaisedToTheFloor() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false, 2000); // a floor at 80% of B0: 1600e8

        feed.set(1, vm.getBlockTimestamp()); // a bad reading, with the fund flat at its watermark
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkClamped(fund, 1, 1600e8);
        // Threshold 1e8 * 1600 / 2000 = 0.80: 20% of 1.00 - 0.80.
        _assertCharged(m, 1e8, 0.04e8, _call(m, 1e8));
        assertEq(m.benchmarkAtWatermark(fund), 1, "B0 takes the reading, not the floor");

        // The bad reading persists and the fund stays flat: measured from the reading, no second phantom charge.
        _assertUntouched(m, _call(m, 0.96e8), 0.96e8);
        feed.set(2000e8, vm.getBlockTimestamp()); // the feed recovers
        _assertUntouched(m, _call(m, 1.5e8), 0.96e8); // the true level now looks like a rise: the fee stops
    }

    function test_benchmark_genuineFallPastTheFloorIsCreditedOnce() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false, 2000);
        feed.set(1000e8, vm.getBlockTimestamp()); // a genuine 50% fall, the fund flat
        _assertCharged(m, 1e8, 0.04e8, _call(m, 1e8)); // credited down to the floor, 1600e8: 20% of 1.00 - 0.80
        assertEq(m.benchmarkAtWatermark(fund), 1000e8, "B0 takes the reading");

        _assertUntouched(m, _call(m, 0.96e8), 0.96e8); // the rest of the fall is forgiven, not charged in steps
        feed.set(1400e8, vm.getBlockTimestamp()); // the benchmark recovers 40%; the fund lags at +27.5%
        _assertUntouched(m, _call(m, 1.224e8), 0.96e8); // threshold 0.96 * 1400 / 1000 = 1.344
    }

    function test_benchmark_steppedReturnIsChargedAtEachStep() public {
        MockFeed feed = new MockFeed();
        feed.set(4000e8, vm.getBlockTimestamp()); // a seed reading twice the true level
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, 2000, false, 0);
        _call(m, 1e8);

        // It comes back to the true 2000e8 in steps, each exactly at the floor, so none is clamped. The fund is
        // flat; every step reads as a 20% fall and is charged, as a genuine stepped fall would be.
        feed.set(3200e8, vm.getBlockTimestamp());
        _assertCharged(m, 1e8, 0.04e8, _call(m, 1e8)); // threshold 0.80
        feed.set(2560e8, vm.getBlockTimestamp());
        _assertCharged(m, 0.96e8, 0.0384e8, _call(m, 0.96e8)); // threshold 0.768
        feed.set(2048e8, vm.getBlockTimestamp());
        _assertCharged(m, 0.9216e8, 0.036864e8, _call(m, 0.9216e8)); // threshold 0.73728
        feed.set(2000e8, vm.getBlockTimestamp());
        _assertCharged(m, 0.884736e8, 0.0041472e8, _call(m, 0.884736e8)); // threshold 0.884736 * 2000 / 2048
        assertEq(m.benchmarkAtWatermark(fund), 2000e8, "B0 at the true level");
        // 11.94% of NAV in all, where the same move in one step past the floor is charged 4%.
    }

    function test_benchmark_badHighSeedChargesOnce() public {
        MockFeed feed = new MockFeed();
        feed.set(2200e8, vm.getBlockTimestamp()); // a seed reading 10% above the true level, inside the floor
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, 2000, false, 0);
        _call(m, 1e8);

        feed.set(2000e8, vm.getBlockTimestamp()); // the true level returns in one step, above the 1760e8 floor
        // Threshold 1e8 * 2000 / 2200 = 0.90909091, rounded up: 20% of 1.00 - 0.90909091 = 0.018181818 per share.
        assertEq(_call(m, 1e8), 18518518329903978087, "fee shares: 18181818000 * S / (1e12 - 18181818000)");
        assertEq(m.highWatermark(fund), 98181819, "watermark at the post-fee price");
        assertEq(m.benchmarkAtWatermark(fund), 2000e8, "B0 corrected to the reading");
        _assertUntouched(m, _call(m, 98181819), 98181819); // and no second charge
    }

    function test_benchmark_highReadingStoredByAChargeChargesOnceMore() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false, 2000);
        feed.set(2200e8, vm.getBlockTimestamp()); // a bad high reading while the true level is 2000e8
        _assertCharged(m, 1.2e8, 0.02e8, _call(m, 1.2e8)); // threshold 1.10, so the fund still clears it
        assertEq(m.benchmarkAtWatermark(fund), 2200e8, "the high reading is stored with the charge");

        feed.set(2000e8, vm.getBlockTimestamp()); // the true level returns, the fund flat at 1.18
        // Threshold 1.18 * 2000 / 2200 = 1.07272728, rounded up: 20% of 1.18 - 1.07272728 = 0.021454544 per share.
        assertEq(_call(m, 1.18e8), 18518517239775872894, "fee shares: 21454544000 * S / (1.18e12 - 21454544000)");
        assertEq(m.highWatermark(fund), 115854546, "watermark at the post-fee price");
        _assertUntouched(m, _call(m, 1.15854546e8), 1.15854546e8); // B0 is the true level again: nothing more
    }

    function test_benchmark_floorRoundsUpAtItsEdge() public {
        MockFeed feed = new MockFeed();
        feed.set(2000e8 + 1, vm.getBlockTimestamp());
        // A floor at 80% of B0: (2000e8 + 1) * 0.8 = 1600e8 + 0.8, rounded up to 1600e8 + 1. The threshold
        // at that level is 1e8 * (1600e8 + 1) / (2000e8 + 1), rounded up to 0.8e8 + 1.
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, 2000, false, 0);
        _call(m, 1e8);

        feed.set(1600e8 + 1, vm.getBlockTimestamp());
        vm.recordLogs();
        _assertUntouched(m, _call(m, 0.8e8 + 1), 1e8);
        assertEq(vm.getRecordedLogs().length, 0, "a reading at the floor is not clamped");

        feed.set(1600e8, vm.getBlockTimestamp());
        vm.expectEmit(address(m));
        emit BenchmarkFee.BenchmarkClamped(fund, 1600e8, 1600e8 + 1);
        _assertUntouched(m, _call(m, 0.8e8 + 1), 1e8); // raised to the floor, so the threshold is still 0.8e8 + 1
        _assertCharged(m, 0.85e8 + 1, 0.01e8, _call(m, 0.85e8 + 1)); // 20% of 0.85e8 + 1 - (0.8e8 + 1)
        assertEq(m.benchmarkAtWatermark(fund), 1600e8, "B0 takes the reading, not the rounded-up floor");
    }

    function test_benchmark_negativeOrFutureAnswerDefers() public {
        MockFeed feed = new MockFeed();
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, FALL, false, 0);
        feed.set(-1, vm.getBlockTimestamp());
        assertEq(_call(m, 1e8), 0);
        assertEq(m.highWatermark(fund), 0, "negative answer: not seeded");
        feed.set(2000e8, vm.getBlockTimestamp() + 1);
        assertEq(_call(m, 1e8), 0);
        assertEq(m.highWatermark(fund), 0, "future update: not seeded");

        feed.set(2000e8, vm.getBlockTimestamp());
        _call(m, 1e8);
        feed.set(2000e8, vm.getBlockTimestamp() + 1);
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
        feed.set(-1, vm.getBlockTimestamp());
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
    }

    function test_benchmark_codelessOrMalformedFeedDefers() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        vm.etch(address(feed), hex""); // the feed loses its code after deployment
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
        vm.etch(address(feed), address(new ShortReplyFeed()).code);
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
    }

    function test_benchmark_rejectsCodelessFeedOrZeroStaleness() public {
        AggregatorV3Interface feed = AggregatorV3Interface(address(new MockFeed()));
        vm.expectRevert(BenchmarkFee.InvalidBenchmark.selector);
        new BenchmarkFee(AggregatorV3Interface(address(0)), 1 days, FALL, false, 0);
        vm.expectRevert(BenchmarkFee.InvalidBenchmark.selector);
        new BenchmarkFee(AggregatorV3Interface(makeAddr("noCode")), 1 days, FALL, false, 0);
        vm.expectRevert(BenchmarkFee.InvalidBenchmark.selector);
        new BenchmarkFee(feed, 0, FALL, false, 0);
    }

    function test_benchmark_rejectsAFallOfTheWholeBenchmark() public {
        AggregatorV3Interface feed = AggregatorV3Interface(address(new MockFeed()));
        vm.expectRevert(BenchmarkFee.InvalidBenchmark.selector);
        new BenchmarkFee(feed, 1 days, 10_000, false, 0);
        assertEq(new BenchmarkFee(feed, 1 days, 9_999, false, 0).maxBenchmarkFallBps(), 9_999);
    }

    function test_benchmark_fourWordReplyDefers() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        vm.etch(address(feed), address(new FourWordFeed()).code);
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
    }

    function test_benchmark_wideRoundIdIsReadNotReverted() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        vm.etch(address(feed), address(new WideRoundIdFeed()).code); // level unchanged at 2000
        _assertCharged(m, 1.5e8, 0.1e8, _call(m, 1.5e8));
    }

    function test_benchmark_gasBurningFeedDefers() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        vm.etch(address(feed), address(new GasBurnerFeed()).code);
        uint256 before = gasleft();
        vm.prank(fund);
        uint256 fee = m.calculatePerformanceFee{gas: 1_000_000}(1.5e8, 0, RATE, S);
        assertLt(before - gasleft(), 200_000, "the feed spends at most its gas limit");
        _assertUntouched(m, fee, 1e8);
    }

    function test_benchmark_gasBurningDecimalsDefers() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        vm.etch(address(feed), address(new DecimalsBurnerFeed()).code);
        uint256 before = gasleft();
        vm.prank(fund);
        uint256 fee = m.calculatePerformanceFee{gas: 1_000_000}(1.5e8, 0, RATE, S);
        assertLt(before - gasleft(), 250_000, "the second call is capped too");
        _assertUntouched(m, fee, 1e8);
    }

    function test_benchmark_moveWithoutAChargeRecordsTheLevel() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.set(2200e8, vm.getBlockTimestamp());
        vm.prank(fund);
        assertEq(m.calculatePerformanceFee(1.2e8, 0, RATE, 0), 0); // no investor shares: moves, charges nothing
        assertEq(m.highWatermark(fund), 1.2e8);
        assertEq(m.benchmarkAtWatermark(fund), 2200e8, "B0 moves with the watermark");
    }

    function test_benchmark_rateRaisedDuringAnOutageDoesNotReachTheDeferredGain() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.setDown(true);
        _assertUntouched(m, _callAt(m, 1.2e8, 1000), 1e8); // the rate-change call, outgoing 10%: deferred
        feed.setDown(false);
        _assertCharged(m, 1.2e8, 0.02e8, _callAt(m, 1.2e8, 2000)); // 10% of the 0.20 outperformance, not 20%
    }

    function test_benchmark_cutWhileTrailingLastsAnotherPeriod() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.set(2400e8, vm.getBlockTimestamp()); // benchmark +20%: the threshold is 1.20
        _callAt(m, 1.1e8, 100); // cut to 1% while trailing the benchmark
        _callAt(m, 1.1e8, 2000); // raised back, still trailing it
        _assertCharged(m, 1.5e8, 0.003e8, _callAt(m, 1.5e8, 2000)); // still 1% of 1.50 - 1.20
        _assertCharged(m, 1.6e8, 0.00103e8, _callAt(m, 1.6e8, 2000)); // 1% again: the previous period's rate
        _assertCharged(m, 1.7e8, 0.020206e8, _callAt(m, 1.7e8, 2000)); // 20% of 1.70 - 1.59897
    }

    function test_benchmark_lowerRateHoldsWhileOutperformanceIsOwedBelowTheWatermark() public {
        MockFeed feed = new MockFeed();
        feed.set(2000e8, vm.getBlockTimestamp());
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, FALL, false, 90 days);
        _call(m, 1e8);
        skip(10 days);
        _callAt(m, 0.9e8, 100); // benchmark -20%, fund -10%: outperformance owed at a price below the watermark
        skip(10 days);
        _callAt(m, 0.9e8, 2000);
        skip(80 days);
        feed.set(1600e8, vm.getBlockTimestamp());
        _assertCharged(m, 0.9e8, 0.001e8, _callAt(m, 0.9e8, 2000)); // 1% of 0.90 - 0.80
    }

    function test_benchmark_decimalsChangeDefers() public {
        (BenchmarkFee m, MockFeed feed) = _benchmark(false);
        feed.setDecimals(6);
        feed.set(2000e6, vm.getBlockTimestamp()); // the same level at a smaller scale would read as a 99% fall
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
        feed.setDecimals(8);
        feed.set(2000e8, vm.getBlockTimestamp());
        _assertCharged(m, 1.5e8, 0.1e8, _call(m, 1.5e8)); // the deferred gain is still charged
    }

    function test_benchmark_absurdAnswerDefers() public {
        MockFeed feed = new MockFeed();
        feed.set(4000, vm.getBlockTimestamp()); // a low-scale index level
        BenchmarkFee m = new BenchmarkFee(AggregatorV3Interface(address(feed)), 1 days, FALL, false, 0);
        _call(m, 1e8);
        feed.set(type(int256).max, vm.getBlockTimestamp()); // watermark * level / 4000 would not fit in 256 bits
        _assertUntouched(m, _call(m, 1.5e8), 1e8);
    }
}
