// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {UnderwriterLimits} from "./UnderwriterLimits.sol";

/// @title RulesUnderwriter
/// @notice The underwriter module of a pool with no back end: it funds every invoice its
///         on-chain limits allow (`UnderwriterLimits`), on terms its owner configured. No
///         transaction other than the factorer's funding call is needed, so a factorer can
///         create an invoice and have it funded with nobody else acting.
/// @dev The terms: `upfrontBps` is `advanceRateBps`, capped by `maxAdvanceRateBps` when that is
///      on; `spreadBps` is `spreadOf(factorer)`; `initialInvoiceValueOverride` is 0, so the
///      invoice is priced on what it still owes at funding (the V2.2 default). `data` is not
///      read. Nothing is used up: the same request is accepted as often as it is made, and the
///      credit module funds an invoice once.
contract RulesUnderwriter is UnderwriterLimits {
    /// @notice `advanceRateBps` changed.
    event AdvanceRateChanged(uint16 advanceRateBps);

    /// @notice The most the pool may advance on an invoice, in bps of its value. 1 to 10_000.
    uint16 public advanceRateBps;

    /// @param creditModule_ The invoice module this module serves. Immutable.
    /// @param factoringPermissions_ The factoring permissions contract, or zero for none.
    /// @param advanceRateBps_ The advance rate, 1 to 10_000 (`ParameterOutOfBounds`).
    /// @param defaultSpreadBps_ The spread of factorers with none of their own, in bps a year.
    constructor(address creditModule_, address factoringPermissions_, uint16 advanceRateBps_, uint16 defaultSpreadBps_)
        UnderwriterLimits(creditModule_, factoringPermissions_)
    {
        _checkAdvanceRate(advanceRateBps_);
        advanceRateBps = advanceRateBps_;
        defaultSpreadBps = defaultSpreadBps_;
    }

    /// @notice Sets the advance rate, 1 to 10_000 (`ParameterOutOfBounds`). Pool owner only.
    function setAdvanceRate(uint16 newAdvanceRateBps) external onlyOwner {
        _checkAdvanceRate(newAdvanceRateBps);
        advanceRateBps = newAdvanceRateBps;
        emit AdvanceRateChanged(newAdvanceRateBps);
    }

    function _checkAdvanceRate(uint16 bps) private pure {
        if (bps == 0 || bps > 10_000) revert ParameterOutOfBounds("advanceRateBps", bps, 1, 10_000);
    }

    /// @dev The owner's advance rate; the spread is set by `_boundTerms` (`spreadOf(factorer)`).
    function _proposeTerms(Request calldata, bytes calldata)
        internal
        view
        override
        returns (Terms memory terms, bytes memory refusal)
    {
        terms.upfrontBps = advanceRateBps;
        return (terms, refusal);
    }
}
