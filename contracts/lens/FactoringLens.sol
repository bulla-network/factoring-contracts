// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "../interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "../interfaces/IInvoiceFactoringModule.sol";
import {IUnderwriterModule} from "../interfaces/IUnderwriterModule.sol";
import {IFactoringLens} from "../interfaces/IFactoringLens.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IProtocolRegistry, ProtocolLimits} from "../interfaces/IProtocolRegistry.sol";
import {IRedemptionQueue} from "../interfaces/IRedemptionQueue.sol";
import {IRateModel} from "../interfaces/IRateModel.sol";
import {ITrancheVault} from "../interfaces/ITrancheVault.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import "../libraries/FeeCalculations.sol";
import {InvoiceMath} from "../libraries/InvoiceMath.sol";
import {InvoiceLens} from "./InvoiceLens.sol";

/// @title FactoringLens
/// @notice Read-only views over a V3 pool that no contract of the pool needs (`IFactoringLens`),
///         and the V2.2 views the ownership map assigns to the lens: the invoice ones of
///         `InvoiceLens`, which take the invoice module's address, and the pool ones below, which
///         take the pool's PoolCore address.
/// @dev Holds no state and no asset and is called by no contract of a pool, so replacing it
///      changes no pool, and one lens serves every pool. A pool view reads the Junior vault: in
///      a single-tranche pool it is the pool's only vault. The invoice figures are computed with
///      the code the module computes with (`FeeCalculations`, `InvoiceMath`) and the same inputs
///      (the underwriter module's terms, the rate model's quote, the registry's protocol fee).
contract FactoringLens is IFactoringLens, InvoiceLens {
    using Math for uint256;

    uint256 private constant BPS = 10_000;

    /// @notice V2.2 `FundInfo`, read from a V3 pool (`getFundInfo`).
    /// @param name The pool's name (`IPoolSettings.poolName`).
    /// @param creationTimestamp PoolCore's `creationTimestamp`.
    /// @param fundBalance Tranche capital not drawn by a credit module, floored at zero.
    /// @param deployedCapital What the credit modules have with borrowers: the invoice modules'
    ///        `deployedCapital`, and `drawnCapitalOf` for any other module.
    /// @param capitalAccount Total tranche capital.
    /// @param price `pricePerShare`.
    /// @param tokensAvailableForRedemption `maxRedeem(pool)`.
    /// @param adminFeeBps The first invoice module's `adminFeeBps`, 0 when there is none.
    /// @param targetYieldBps 0: a V3 pool has no target yield; the rate model prices each draw.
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

    // ------------------------------------------------------------------
    // IFactoringLens
    // ------------------------------------------------------------------

    /// @inheritdoc IFactoringLens
    function projectedAvailableCapital(address pool, uint64 targetTimestamp) public view returns (uint256) {
        IPoolCore core = IPoolCore(pool);
        IRedemptionQueue queue = IRedemptionQueue(core.getTopology().queue);
        uint256 total;
        uint256 leaving;
        for (uint256 i; i < 2; ++i) {
            Tranche t = Tranche(i);
            uint256 capital = core.trancheCapital(t);
            total += capital;
            uint256 shares = queue.pendingSharesMaturingBy(t, targetTimestamp);
            if (t == Tranche.JUNIOR) shares -= queue.pendingSwitchSharesMaturingBy(targetTimestamp);
            leaving += _valueOf(core, t, capital, shares);
        }
        return total > leaving ? total - leaving : 0;
    }

    /// @inheritdoc IFactoringLens
    function projectedDrawCapacity(address pool, uint64 targetTimestamp) external view returns (uint256) {
        IPoolCore core = IPoolCore(pool);
        uint256 drawn = core.drawnCapital();
        uint256 available = projectedAvailableCapital(pool, targetTimestamp);
        uint256 capacity = available > drawn ? available - drawn : 0;

        IPoolSettings settings = IPoolSettings(core.settings());
        uint256 minBps = settings.minJuniorRatioBps();
        (uint16 pendingBps, uint64 applicableAt) = settings.pendingMinJuniorRatioBps();
        if (applicableAt != 0 && applicableAt <= targetTimestamp) minBps = pendingBps;
        if (minBps == 0) return capacity;

        uint256 junior = core.trancheCapital(Tranche.JUNIOR);
        // Every Junior request maturing by then, to redeem or to switch, leaves Junior capital.
        uint256 juniorShares = IRedemptionQueue(core.getTopology().queue).pendingSharesMaturingBy(Tranche.JUNIOR, targetTimestamp);
        uint256 leaving = _valueOf(core, Tranche.JUNIOR, junior, juniorShares);
        uint256 juniorAt = junior > leaving ? junior - leaving : 0;
        uint256 maxDrawn = juniorAt * BPS / minBps;
        uint256 cover = maxDrawn > drawn ? maxDrawn - drawn : 0;
        return cover < capacity ? cover : capacity;
    }

    // ------------------------------------------------------------------
    // V2.2 pool views
    // ------------------------------------------------------------------

    /// @notice V2.2 `pricePerShare`: the realized value of one whole share,
    ///         `ITrancheVault.convertToAssets(10 ** decimals)`.
    function pricePerShare(address pool) public view returns (uint256) {
        ITrancheVault vault = _juniorVault(pool);
        return vault.convertToAssets(10 ** IERC20Metadata(address(vault)).decimals());
    }

    /// @notice V2.2 `maxRedeem()`: the shares the pool's liquidity pays out at the realized
    ///         price, `IPoolCore.availableLiquidity()` converted to shares (rounded down). 0 when
    ///         the tranche has no capital.
    function maxRedeem(address pool) public view returns (uint256) {
        IPoolCore core = IPoolCore(pool);
        if (core.trancheCapital(Tranche.JUNIOR) == 0) return 0;
        return _juniorVault(pool).convertToShares(core.availableLiquidity());
    }

    /// @notice V2.2 `maxRedeem(owner)`: the smaller of `owner`'s shares and `maxRedeem(pool)`.
    function maxRedeem(address pool, address owner) external view returns (uint256) {
        return Math.min(IERC20Metadata(address(_juniorVault(pool))).balanceOf(owner), maxRedeem(pool));
    }

    /// @notice V2.2 `maxWithdraw(owner)`: the smaller of the value of `owner`'s shares and
    ///         `IPoolCore.availableLiquidity()`.
    function maxWithdraw(address pool, address owner) external view returns (uint256) {
        ITrancheVault vault = _juniorVault(pool);
        uint256 value = vault.convertToAssets(IERC20Metadata(address(vault)).balanceOf(owner));
        return Math.min(value, IPoolCore(pool).availableLiquidity());
    }

    /// @notice V2.2 `previewWithdraw`: the shares a request must burn for `assets` at the
    ///         realized price, rounded up. One share per asset while the tranche has no shares.
    function previewWithdraw(address pool, uint256 assets) external view returns (uint256) {
        ITrancheVault vault = _juniorVault(pool);
        uint256 supply = IERC20Metadata(address(vault)).totalSupply();
        if (supply == 0) return assets;
        return assets.mulDiv(supply, IPoolCore(pool).trancheCapital(Tranche.JUNIOR), Math.Rounding.Ceil);
    }

    /// @notice V2.2 `getFundInfo`, from a V3 pool. See `FundInfo` for each field.
    function getFundInfo(address pool) external view returns (FundInfo memory info) {
        IPoolCore core = IPoolCore(pool);
        IPoolCore.Topology memory topology = core.getTopology();
        uint256 capital = core.trancheCapital(Tranche.SENIOR) + core.trancheCapital(Tranche.JUNIOR);
        uint256 drawn = core.drawnCapital();

        uint256 deployed;
        uint16 adminFee;
        bool adminFeeRead;
        for (uint256 i; i < topology.creditModules.length; ++i) {
            address module = topology.creditModules[i];
            try IInvoiceFactoringModule(module).deployedCapital() returns (uint256 d) {
                deployed += d;
                if (!adminFeeRead) {
                    adminFee = IInvoiceFactoringModule(module).adminFeeBps();
                    adminFeeRead = true;
                }
            } catch {
                deployed += core.drawnCapitalOf(module);
            }
        }

        info = FundInfo({
            name: IPoolSettings(topology.settings).poolName(),
            creationTimestamp: core.creationTimestamp(),
            fundBalance: capital > drawn ? capital - drawn : 0,
            deployedCapital: deployed,
            capitalAccount: capital,
            price: pricePerShare(pool),
            tokensAvailableForRedemption: maxRedeem(pool),
            adminFeeBps: adminFee,
            targetYieldBps: 0
        });
    }

    // ------------------------------------------------------------------
    // V2.2 invoice view
    // ------------------------------------------------------------------

    /// @notice V2.2 `calculateTargetFees`: what funding `invoiceId` now for an advance of
    ///         `factorerUpfrontBps` would draw, charge and pay, on the terms the module would
    ///         fund it on (`fundInvoices`): the underwriter module's terms for the invoice's
    ///         creditor as factorer and receiver, the rate model's quote clamped to the
    ///         module's `rateBounds`, the registry's protocol fee for the time to the due date,
    ///         and the insurance premium while the pool has an insurer.
    ///         For an invoice the module has funded, as V2.2 does, it answers from the module's
    ///         record: the terms and rate fixed at funding, the protocol fee charged at funding
    ///         and the current insurance premium, for the time from now to the due date.
    /// @dev Reverts with the refusal `IInvoiceFactoringModule.previewUnderwriteById` gives when
    ///      the module would not fund an invoice it has not funded for its creditor, and with
    ///      `InvalidPercentage` when `factorerUpfrontBps` is 0 or above a funded invoice's
    ///      approved `upfrontBps`, as V2.2.
    /// @return fundedAmountGross What the module would draw for the invoice.
    /// @return adminFee The target admin fee.
    /// @return targetInterest The target interest.
    /// @return targetSpreadAmount The target spread.
    /// @return protocolFee The protocol fee (an annual rate for the time to the due date).
    /// @return insurancePremium The insurance premium.
    /// @return netFundedAmount What the factorer would receive.
    function calculateTargetFees(address module, uint256 invoiceId, uint16 factorerUpfrontBps)
        external
        view
        returns (
            uint256 fundedAmountGross,
            uint256 adminFee,
            uint256 targetInterest,
            uint256 targetSpreadAmount,
            uint256 protocolFee,
            uint256 insurancePremium,
            uint256 netFundedAmount
        )
    {
        IInvoiceFactoringModule m = IInvoiceFactoringModule(module);
        if (m.invoiceStatus(invoiceId) != IInvoiceFactoringModule.InvoiceStatus.NONE) {
            return _fundedTargetFees(m, invoiceId, factorerUpfrontBps);
        }
        IInvoiceProviderAdapterV3.Invoice memory invoiceV3 = m.invoiceProviderAdapter().getInvoiceDetails(invoiceId);
        (bool allowed, IUnderwriterModule.Terms memory terms, bytes memory refusal) =
            m.previewUnderwriteById(invoiceId, invoiceV3.creditor, invoiceV3.creditor, factorerUpfrontBps, "");
        if (!allowed) {
            assembly ("memory-safe") {
                revert(add(refusal, 32), mload(refusal))
            }
        }
        IInvoiceProviderAdapterV2.Invoice memory invoice = InvoiceMath.toV2Invoice(invoiceV3);
        IPoolCore core = IPoolCore(m.poolCore());
        IPoolSettings settings = IPoolSettings(core.settings());

        IInvoiceFactoringModule.InvoiceApproval memory approval =
            _approvalAtFunding(m, core, settings, terms, invoice, factorerUpfrontBps);
        protocolFee = _protocolFee(core, approval.initialInvoiceValue, approval.invoiceDueDate);
        uint16 premiumBps = settings.insurer() == address(0) ? 0 : m.insuranceFeeBps();
        (fundedAmountGross, adminFee, targetInterest, targetSpreadAmount,, insurancePremium,) =
            FeeCalculations.calculateTargetFees(approval, invoice, factorerUpfrontBps, 0, premiumBps);
        uint256 totalFees = adminFee + targetInterest + targetSpreadAmount + protocolFee + insurancePremium;
        netFundedAmount = fundedAmountGross > totalFees ? fundedAmountGross - totalFees : 0;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev `calculateTargetFees` of a funded invoice, from the module's record.
    function _fundedTargetFees(IInvoiceFactoringModule m, uint256 invoiceId, uint16 factorerUpfrontBps)
        private
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256)
    {
        IInvoiceFactoringModule.InvoiceApproval memory approval = _record(address(m), invoiceId);
        if (factorerUpfrontBps == 0 || factorerUpfrontBps > approval.feeParams.upfrontBps) {
            revert IInvoiceFactoringModule.InvalidPercentage();
        }
        IPoolSettings settings = IPoolSettings(IPoolCore(m.poolCore()).settings());
        uint16 premiumBps = settings.insurer() == address(0) ? 0 : m.insuranceFeeBps();
        uint256[7] memory r;
        (r[0], r[1], r[2], r[3],, r[5],) = FeeCalculations.calculateTargetFees(
            approval, _invoice(address(m), invoiceId), factorerUpfrontBps, 0, premiumBps
        );
        r[4] = approval.invoiceDueDate > approval.fundedTimestamp
            ? Math.mulDiv(
                approval.initialInvoiceValue,
                uint256(approval.feeParams.protocolFeeBps) * (approval.invoiceDueDate - approval.fundedTimestamp),
                BPS * 365 days
            )
            : 0;
        uint256 totalFees = r[1] + r[2] + r[3] + r[4] + r[5];
        r[6] = r[0] > totalFees ? r[0] - totalFees : 0;
        return (r[0], r[1], r[2], r[3], r[4], r[5], r[6]);
    }

    function _juniorVault(address pool) private view returns (ITrancheVault) {
        return ITrancheVault(IPoolCore(pool).trancheVault(Tranche.JUNIOR));
    }

    /// @dev Current value of `shares` of tranche `t` at the realized price; 0 for a tranche with
    ///      no vault or no shares.
    function _valueOf(IPoolCore core, Tranche t, uint256 capital, uint256 shares) private view returns (uint256) {
        if (shares == 0) return 0;
        address vault = core.trancheVault(t);
        if (vault == address(0)) return 0;
        uint256 supply = IERC20Metadata(vault).totalSupply();
        return supply == 0 ? 0 : shares.mulDiv(capital, supply);
    }

    /// @dev The record the module writes at funding, before the amounts
    ///      (`InvoiceFactoringModule._approvalAtFunding`).
    function _approvalAtFunding(
        IInvoiceFactoringModule m,
        IPoolCore core,
        IPoolSettings settings,
        IUnderwriterModule.Terms memory terms,
        IInvoiceProviderAdapterV2.Invoice memory invoice,
        uint16 factorerUpfrontBps
    ) private view returns (IInvoiceFactoringModule.InvoiceApproval memory approval) {
        uint256 value = terms.initialInvoiceValueOverride != 0
            ? terms.initialInvoiceValueOverride
            : invoice.invoiceAmount - invoice.paidAmount;
        uint16 rate = _quoteRate(m, core, settings, value.mulDiv(factorerUpfrontBps, BPS), invoice.dueDate);
        approval.approved = true;
        approval.validUntil = block.timestamp;
        approval.creditor = invoice.creditor;
        approval.fundedTimestamp = block.timestamp;
        approval.feeParams = IInvoiceFactoringModule.FeeParams({
            targetYieldBps: rate,
            spreadBps: terms.spreadBps,
            upfrontBps: terms.upfrontBps,
            protocolFeeBps: _protocolFeeAprBps(core),
            adminFeeBps: m.adminFeeBps(),
            impairmentGrossGainBps: m.impairmentGrossGainBps(),
            recoveryProfitRatioBps: m.recoveryProfitRatioBps()
        });
        approval.initialInvoiceValue = value;
        approval.initialPaidAmount = invoice.paidAmount;
        approval.invoiceDueDate = invoice.dueDate;
        approval.impairmentDate = invoice.dueDate + invoice.impairmentGracePeriod;
        approval.perSecondInterestRateRay = FeeCalculations.calculatePerSecondInterestRateRay(value, rate);
    }

    /// @dev The rate model's quote clamped to the module's `rateBounds` (`_quoteRate` of the module).
    function _quoteRate(
        IInvoiceFactoringModule m,
        IPoolCore core,
        IPoolSettings settings,
        uint256 drawAmount,
        uint256 dueDate
    ) private view returns (uint16) {
        uint256 tenor = dueDate > block.timestamp ? dueDate - block.timestamp : 0;
        uint16 quote = IRateModel(settings.rateModel()).getBorrowRateBps(address(core), drawAmount, tenor);
        (uint16 minRate, uint16 maxRate) = m.rateBounds();
        if (quote < minRate) return minRate;
        if (quote > maxRate) return maxRate;
        return quote;
    }

    function _protocolFeeAprBps(IPoolCore core) private view returns (uint16) {
        uint16 rate = IProtocolRegistry(core.registry()).protocolFeeAprBps();
        return rate > ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS ? ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS : rate;
    }

    /// @dev Protocol fee of an invoice funded now (INV-23), as the module computes it.
    function _protocolFee(IPoolCore core, uint256 value, uint256 dueDate) private view returns (uint256) {
        if (dueDate <= block.timestamp) return 0;
        return Math.mulDiv(value, uint256(_protocolFeeAprBps(core)) * (dueDate - block.timestamp), BPS * 365 days);
    }
}
