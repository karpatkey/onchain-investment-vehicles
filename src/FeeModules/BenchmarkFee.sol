// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {
    AggregatorV3Interface
} from "chainlink-brownie-contracts/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {PeriodicWatermarkFee} from "./PeriodicWatermarkFee.sol";

/// @title BenchmarkFee
/// @notice Fee on outperformance of a benchmark read from a Chainlink-style feed. The watermark is carried
///         forward at the benchmark's return: a fund whose watermark was set when the benchmark stood at B0
///         owes a fee only above `watermark * B / B0`, and `feePct` of the excess. A shortfall against the
///         benchmark carries forward: the watermark and B0 move together, only when a call charges a fee, finds no
///         investor shares, or charges a fee that rounds to 0 shares
///         (pinned: test/FeeStructures.t.sol::test_benchmark_underperformanceIsMadeUpBeforeTheNextFee).
/// @dev    With `requireAbsoluteGain` false, a fund that loses less than a falling benchmark is charged even
///         though its investors lost money. Setting it true also requires the price to be above the watermark
///         itself.
///
///         The benchmark must be in the same unit as the fund's price: a WETH-priced fund measured against an
///         ETH/USD feed is charged when ETH falls and its own price does not.
///
///         The feed is read when the call executes, while `sharesPrice` is whatever price the caller passes:
///         the operator's price, struck when the settlement was prepared, or on `setPerformanceFeeRate` the last
///         settled price. If the benchmark moves in between, the outperformance is mismeasured in either
///         direction by about `feePct` times that move.
///
///         A feed with no code, a reverting, short or malformed reply, a reply that needs more than
///         `FEED_GAS_LIMIT` gas, an answer of 0 or less or above `type(int128).max`, a `decimals()` other than the
///         one read at deployment, or no update within `maxStaleness` defers the fee: nothing is charged, and the
///         watermark and its benchmark level stay put, so a seeded fund's fee is deferred rather than lost. The
///         rate passed in still counts toward the lowest-rate rule, so a rate raised during the outage does not
///         reach the deferred gain. An unseeded fund is seeded at the first usable reading, and gains before it are
///         not charged (pinned: test/FeeStructures.t.sol::test_benchmark_unusableFeedDefersInsteadOfReverting,
///         test/FeeStructures.t.sol::test_benchmark_codelessOrMalformedFeedDefers,
///         test/FeeStructures.t.sol::test_benchmark_gasBurningFeedDefers,
///         test/FeeStructures.t.sol::test_benchmark_rateRaisedDuringAnOutageDoesNotReachTheDeferredGain,
///         test/FeeStructures.t.sol::test_benchmark_decimalsChangeDefers, test/FeeStructures.t.sol::test_benchmark_absurdAnswerDefers).
///
///         Only the ratio of two readings is used, so the feed's decimals do not matter as long as they do not
///         change; while the feed's `decimals()` differs from the value read at deployment, every reading is
///         unusable and the fee is deferred.
///
///         A reading more than `maxBenchmarkFallBps` below B0 is raised to that floor for the threshold, so the
///         threshold never falls below `(10_000 - maxBenchmarkFallBps) / 10_000` of the watermark. The feed is
///         trusted, but a wrong low reading (a clamped `minAnswer`, a misconfigured aggregator) would otherwise
///         drop the threshold toward 0 and charge `feePct` of almost the whole price. When the watermark moves, B0
///         takes the reading itself, not the floor, so the next call measures from the reading: a wrong reading
///         that stays put charges no second phantom gain, and a genuine fall past the floor is credited only down
///         to it, the rest forgiven. The floor bounds each call, not the total: a reading that moves in steps, each
///         inside the floor, is charged at each step, as a genuine move in steps is. Once a wrong low reading is
///         B0, the true level looks like a rise, so the fee stops until the fund beats it or the module is
///         replaced, in investors' favour. A floor rather than a band that defers: B0 moves only with the
///         watermark, which a deferred call never moves, so deferring past a band would defer the fee for good
///         after a genuine large fall.
///
///         Nothing bounds a high reading or the seed. A high reading raises the threshold; if the price still
///         clears it, the watermark moves (with a charge, or without one when there are no investor shares or the
///         fee rounds to 0 shares) and B0 takes the high reading, so the return to the true level is charged like
///         a fall, against thresholds the floor bounds as above. The seed stores its reading as B0 as it is: a
///         wrong high seed is charged the same way when the true level returns, and a wrong low seed stops the fee
///         as above. Check `benchmarkAtWatermark` after the seed
///         (pinned: test/FeeStructures.t.sol::test_benchmark_badLowReadingIsRaisedToTheFloor,
///         test/FeeStructures.t.sol::test_benchmark_floorRoundsUpAtItsEdge,
///         test/FeeStructures.t.sol::test_benchmark_genuineFallPastTheFloorIsCreditedOnce,
///         test/FeeStructures.t.sol::test_benchmark_steppedReturnIsChargedAtEachStep,
///         test/FeeStructures.t.sol::test_benchmark_badHighSeedChargesOnce,
///         test/FeeStructures.t.sol::test_benchmark_highReadingStoredByAChargeChargesOnceMore).
///
///         Operating notes. `maxStaleness` should sit just above the feed's heartbeat; nothing ties it there.
///         There is no L2 sequencer-uptime check: on an L2, only `maxStaleness` keeps out a reading left over from
///         a sequencer outage. The feed and its decimals are immutable, so a deprecated feed or a decimals change
///         defers the fee for good, and replacing the module re-seeds it, forgiving the gains in between.
///         KpkShares restarts its 6-hour clock before calling the module, so a deferred settlement still uses up
///         that window.
contract BenchmarkFee is PeriodicWatermarkFee {
    /// @notice Gas each feed call may use; a reading makes two calls, `latestRoundData` and then `decimals`. A
    ///         call that needs more makes the reading unusable, so a misbehaving feed costs a settlement at most
    ///         about twice this (pinned: test/FeeStructures.t.sol::test_benchmark_gasBurningFeedDefers,
    ///         test/FeeStructures.t.sol::test_benchmark_gasBurningDecimalsDefers).
    uint256 public constant FEED_GAS_LIMIT = 100_000;

    /// @notice The benchmark feed.
    AggregatorV3Interface public immutable benchmark;

    /// @notice Oldest acceptable feed update, in seconds.
    uint256 public immutable maxStaleness;

    /// @notice Largest fall below B0, in basis points, that a reading is credited with; for the threshold, a lower
    ///         reading is raised to B0 * (10_000 - maxBenchmarkFallBps) / 10_000, rounded up.
    uint256 public immutable maxBenchmarkFallBps;

    /// @notice Whether a fee also requires the price to be above the watermark, not only above the benchmark.
    bool public immutable requireAbsoluteGain;

    /// @notice The feed's `decimals()` at deployment; a reading taken at any other scale is unusable.
    uint8 public immutable feedDecimals;

    /// @notice Benchmark level when each fund's watermark was last seeded or moved.
    mapping(address => uint256) public benchmarkAtWatermark;

    /// @notice Emitted when a seeding or due call finds the feed unusable and defers the fee, although the
    ///         watermark and B0 stay put, so that an outage is visible on-chain.
    /// @param fund The calling fund (msg.sender).
    event BenchmarkDeferred(address indexed fund);

    /// @notice Emitted when a due call's reading is below the floor and the threshold uses the floor instead.
    /// @param fund    The calling fund (msg.sender).
    /// @param reading The feed's answer.
    /// @param floor   The level used instead.
    event BenchmarkClamped(address indexed fund, uint256 reading, uint256 floor);

    error InvalidBenchmark();

    /// @param benchmark_             The benchmark feed.
    /// @param maxStaleness_          Oldest acceptable feed update, in seconds; not 0.
    /// @param maxBenchmarkFallBps_   Largest fall below B0 credited to a reading, in basis points; below 10_000.
    /// @param requireAbsoluteGain_   Whether a fee also requires the price to be above the watermark.
    /// @param crystallizationPeriod_ Minimum time between two charges, in seconds; 0 for every call.
    constructor(
        AggregatorV3Interface benchmark_,
        uint256 maxStaleness_,
        uint256 maxBenchmarkFallBps_,
        bool requireAbsoluteGain_,
        uint256 crystallizationPeriod_
    ) PeriodicWatermarkFee(crystallizationPeriod_) {
        if (address(benchmark_).code.length == 0 || maxStaleness_ == 0 || maxBenchmarkFallBps_ >= 10_000) {
            revert InvalidBenchmark();
        }
        benchmark = benchmark_;
        feedDecimals = benchmark_.decimals();
        maxStaleness = maxStaleness_;
        maxBenchmarkFallBps = maxBenchmarkFallBps_;
        requireAbsoluteGain = requireAbsoluteGain_;
    }

    /// @dev Charges `feePct` of the gain above the benchmark-adjusted watermark, and records the feed's reading
    ///      (not the floored level the threshold used) whenever the watermark moves.
    function _crystallizeDue(uint256 sharesPrice, uint256 watermark, uint256 feePct, uint256 netSupply, uint256)
        internal
        override
        returns (uint256 fee, uint256 newWatermark)
    {
        uint256 reading = _benchmarkLevel();
        if (reading == 0) {
            emit BenchmarkDeferred(msg.sender);
            return (0, watermark);
        }
        uint256 b0 = benchmarkAtWatermark[msg.sender];
        // Both rounded up, in investors' favour.
        uint256 floor = Math.mulDiv(b0, 10_000 - maxBenchmarkFallBps, 10_000, Math.Rounding.Ceil);
        uint256 level = reading;
        if (reading < floor) {
            emit BenchmarkClamped(msg.sender, reading, floor);
            level = floor;
        }
        uint256 threshold = Math.mulDiv(watermark, level, b0, Math.Rounding.Ceil);
        if (requireAbsoluteGain && threshold < watermark) threshold = watermark;
        if (sharesPrice <= threshold) return (0, watermark);
        (fee, newWatermark) = _sizeExact(sharesPrice, (sharesPrice - threshold) * feePct, netSupply);
        // Mirrors the base's no-op test, so B0 moves exactly when the base stores the new watermark. B0 takes the
        // reading, not the floor: a floored B0 would clamp the same reading again at the next call and charge again.
        if (fee != 0 || newWatermark != watermark) benchmarkAtWatermark[msg.sender] = reading;
    }

    /// @dev Seeding needs a benchmark level to measure from; records it.
    function _canSeed() internal override returns (bool) {
        uint256 level = _benchmarkLevel();
        if (level == 0) {
            emit BenchmarkDeferred(msg.sender);
            return false;
        }
        benchmarkAtWatermark[msg.sender] = level;
        return true;
    }

    /// @dev The feed's latest answer, or 0 if it is unusable. Raw `staticcall`s with a fixed gas limit and a
    ///      five-word output buffer: `try`/`catch` cannot catch a reply that fails to decode (an address with no
    ///      code replies with nothing), and `abi.decode` range-checks the two `uint80` round ids, which are unused.
    ///      Capping the answer at `type(int128).max` keeps `watermark * level` inside 256 bits for any watermark
    ///      below 2^128.
    function _benchmarkLevel() internal view returns (uint256) {
        address feed = address(benchmark);
        bytes4 roundSelector = AggregatorV3Interface.latestRoundData.selector;
        bytes4 decimalsSelector = AggregatorV3Interface.decimals.selector;
        uint256 gasLimit = FEED_GAS_LIMIT;
        bool ok;
        int256 answer;
        uint256 updatedAt;
        uint256 decimals;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, roundSelector)
            ok := staticcall(gasLimit, feed, ptr, 4, ptr, 160)
            // A separate statement: Yul evaluates arguments right to left, so `returndatasize()` inside the same
            // expression would be read before the call.
            if lt(returndatasize(), 160) { ok := 0 }
            answer := mload(add(ptr, 32))
            updatedAt := mload(add(ptr, 96))
            if ok {
                mstore(ptr, decimalsSelector)
                ok := staticcall(gasLimit, feed, ptr, 4, ptr, 32)
                if lt(returndatasize(), 32) { ok := 0 }
                decimals := mload(ptr)
            }
        }
        if (
            !ok || decimals != feedDecimals || answer <= 0 || answer > type(int128).max || updatedAt > block.timestamp
                || block.timestamp - updatedAt > maxStaleness
        ) return 0;
        return uint256(answer);
    }
}
