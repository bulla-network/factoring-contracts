// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

/// @notice Version-neutral structs and errors of the pool, so test files do not name a pool version.
/// @dev The structs have the shape of the V2.2 ones (`IBullaFactoringV2_2`); a fixture converts them to the types of
///      the pool it drives. Errors are redeclared: a selector depends only on the signature, so
///      `PoolTypes.InsufficientFunds.selector` equals the pool's own selector.
///      This interface is a namespace only. Nothing implements it and nothing is called through it.
interface PoolTypes {
    struct FeeParams {
        uint16 targetYieldBps;
        uint16 spreadBps;
        uint16 upfrontBps;
        uint16 protocolFeeBps;
        uint16 adminFeeBps;
        uint16 impairmentGrossGainBps;
        uint16 recoveryProfitRatioBps;
    }

    struct FundInfo {
        string name;
        uint256 creationTimestamp;
        uint256 fundBalance;
        uint256 deployedCapital;
        uint256 capitalAccount;
        uint256 price;
        uint256 tokensAvailableForRedemption;
        uint16 adminFeeBps;
        uint256 targetYieldBps;
    }

    struct ApproveInvoiceParams {
        uint256 invoiceId;
        uint16 targetYieldBps;
        uint16 spreadBps;
        uint16 upfrontBps;
        uint256 initialInvoiceValueOverride;
    }

    struct FundInvoiceParams {
        uint256 invoiceId;
        uint16 factorerUpfrontBps;
        uint8 receiverAddressIndex;
    }

    error CallerNotUnderwriter();
    error FunctionNotSupported();
    error UnauthorizedDeposit(address caller);
    error UnauthorizedWithdrawal(address caller);
    error UnauthorizedRedeem(address caller);
    error UnauthorizedFactoring(address caller);
    error InvoiceAlreadyPaid();
    error CallerNotOriginalCreditor();
    error CallerNotBullaDao();
    error NoFeesToWithdraw();
    error InvalidAddress();
    error InvoiceCannotBePaid();
    error InvoiceTokenMismatch();
    error InvoiceAlreadyFunded();
    error InsufficientFunds(uint256 available, uint256 required);
    error RedemptionQueueNotEmpty();
    error InvoiceNotActive();
    error InvoiceSetPaidCallbackFailed();
    error InvoiceNotApproved();
    error ApprovalExpired();
    error InvoiceCanceled();
    error InvoicePaidAmountChanged();
    error InvalidPercentage();
    error InvoiceCreditorChanged();
    error InvoiceNotPaid();
    error InvoiceNotImpaired();
    error CallerNotInsurer();
    error InvalidReceiverAddressIndex();
    error InvoiceAlreadyImpaired();
    error InvoiceImpairFailed();
    error ImpairmentGrossGainBpsMustBePositive();
    error UnauthorizedReceiverAddress(address receiver);
    error UnauthorizedTransfer(address account);
    error FeesExceedFundedAmount();
}
