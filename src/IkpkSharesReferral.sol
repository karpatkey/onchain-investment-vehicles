// SPDX-License-Identifier: MIT
pragma solidity ^0.8;

/// @title IkpkSharesReferral - Referral-tagged subscriptions for KpkShares funds
/// @notice Implemented by `KpkSharesReferral`, the implementation a fund upgrades to when it opts in. Funds still on
///         `KpkShares` do not implement it: `referralVersion()` reverts on them.
interface IkpkSharesReferral {
    /// @notice Emitted by `requestSubscriptionWithReferral`, right after the `SubscriptionRequest` it creates.
    /// @param requestId The subscription request the code is attached to.
    /// @param referralCode The caller-supplied code. Unvalidated: any value, zero included, is recorded as given.
    event SubscriptionReferral(uint256 indexed requestId, bytes32 indexed referralCode);

    /// @notice `requestSubscription` plus a referral code, recorded in `SubscriptionReferral`.
    /// @dev The request, transfers, checks and reverts are exactly those of `requestSubscription`.
    /// @param assetsIn The amount of assets to subscribe
    /// @param minSharesOut The minimum amount of shares to receive (slippage protection)
    /// @param subscriptionAsset The address of the asset being subscribed
    /// @param receiver The address that will receive the shares
    /// @param referralCode The referral code, e.g. a short string right-padded to 32 bytes
    /// @return requestId The ID of the created subscription request
    function requestSubscriptionWithReferral(
        uint256 assetsIn,
        uint256 minSharesOut,
        address subscriptionAsset,
        address receiver,
        bytes32 referralCode
    ) external returns (uint256 requestId);

    /// @notice Feature probe for frontends. `KpkShares` has no fallback, so on a fund that has not been upgraded the
    ///         call reverts, which means referrals are unsupported there.
    /// @return The referral feature version, currently 1.
    function referralVersion() external pure returns (uint256);
}
