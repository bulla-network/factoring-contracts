// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {BullaFactoringV2_2} from "test/reference/v2_2/BullaFactoring.sol";
import {IBullaFactoringV2_2} from "test/reference/v2_2/interfaces/IBullaFactoring.sol";
import {IInvoiceProviderAdapterV2} from "contracts/interfaces/IInvoiceProviderAdapter.sol";
import {IRedemptionQueue} from "test/reference/v2_2/interfaces/IRedemptionQueue.sol";
import {Permissions} from "contracts/Permissions.sol";
import {PoolFixture} from "./PoolFixture.sol";
import {V2ReferenceCasts} from "./V2ReferenceCasts.sol";
import {PoolTypes} from "./PoolTypes.sol";

/// @notice `PoolFixture` on the frozen, byte-identical V2.2 reference copy under `test/reference/v2_2/`: one contract
///         is the vault, the credit module and the custodian.
/// @dev Every function is the direct call it replaced in the test files, so the external call sequence of a test is
///      what it was before the seam.
abstract contract V2Fixture is PoolFixture, V2ReferenceCasts {
    /// @dev The concrete V2.2 pool. Only test files that are V2.2-specific (redemption queue, insurance, fund
    ///      manager, GHO facilitator) may use it; everything else goes through `PoolFixture`.
    BullaFactoringV2_2 public bullaFactoring;

    /// @dev The pool's asset, kept here so the asset helpers below make a single external call.
    IERC20 private _poolAsset;

    Vm private constant _cheats = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    // ============ Where V3 differs from V2.2 on purpose: the V2.2 side ============
    // What each function expects of V3 is stated in `PoolFixture` and written in `V3Fixture`.

    /// @dev V2.2 runs every carried test.
    modifier v2Only(V2Only) override {
        _;
    }

    function _expectRevertUnauthorizedDeposit(address refused, address) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.UnauthorizedDeposit.selector, refused));
    }

    function _expectRevertUnauthorizedSender(address account) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.UnauthorizedTransfer.selector, account));
    }

    function _expectRevertUnauthorizedRecipient(address account) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.UnauthorizedTransfer.selector, account));
    }

    function _expectRevertNotUnderwriter(address) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.CallerNotUnderwriter.selector));
    }

    function _expectRevertNotOwner(address caller) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
    }

    function _expectRevertNotBullaDao(address) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.CallerNotBullaDao.selector));
    }

    function _expectRevertInsufficientFunds(uint256 available, uint256 required) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.InsufficientFunds.selector, available, required));
    }

    function _expectRevertZeroUnderwriter() internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.InvalidAddress.selector));
    }

    function _expectRevertNoFeesToWithdraw() internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(PoolTypes.NoFeesToWithdraw.selector));
    }

    function _expectRevertReconcileOfClosedInvoice() internal virtual override {
        _cheats.expectRevert();
    }

    function _expectEmitInvoiceApproved(
        uint256 invoiceId,
        uint256 validUntil,
        PoolTypes.FeeParams memory feeParams,
        uint256
    ) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(bullaFactoring));
        emit IBullaFactoringV2_2.InvoiceApproved(
            invoiceId,
            validUntil,
            IBullaFactoringV2_2.FeeParams({
                targetYieldBps: feeParams.targetYieldBps,
                spreadBps: feeParams.spreadBps,
                upfrontBps: feeParams.upfrontBps,
                protocolFeeBps: feeParams.protocolFeeBps,
                adminFeeBps: feeParams.adminFeeBps,
                impairmentGrossGainBps: feeParams.impairmentGrossGainBps,
                recoveryProfitRatioBps: feeParams.recoveryProfitRatioBps
            })
        );
    }

    function _expectEmitProtocolFeesWithdrawn(address recipient, uint256 amount) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(bullaFactoring));
        emit IBullaFactoringV2_2.ProtocolFeesWithdrawn(recipient, amount);
    }

    function _expectEmitBullaDaoAddressChanged(address oldAddress, address newAddress) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(bullaFactoring));
        emit IBullaFactoringV2_2.BullaDaoAddressChanged(oldAddress, newAddress);
    }

    function _expectEmitProtocolFeeBpsChanged(uint16 oldBps, uint16 newBps) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(bullaFactoring));
        emit IBullaFactoringV2_2.ProtocolFeeBpsChanged(oldBps, newBps);
    }

    function _expectEmitDepositPermissionsChanged(address newPermissions) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(bullaFactoring));
        emit IBullaFactoringV2_2.DepositPermissionsChanged(newPermissions);
    }

    // ============ Deployment and addresses ============

    function _deployPool(PoolParams memory params) internal virtual override {
        _poolAsset = params.asset;
        bullaFactoring = new BullaFactoringV2_2(
            params.asset,
            _v2(params.invoiceProviderAdapter),
            params.underwriter,
            _v2(params.depositPermissions),
            _v2(params.redeemPermissions),
            _v2(params.factoringPermissions),
            params.bullaDao,
            params.protocolFeeBps,
            params.adminFeeBps,
            params.poolName,
            params.targetYieldBps,
            params.tokenName,
            params.tokenSymbol,
            params.insurer,
            params.insuranceFeeBps,
            params.impairmentGrossGainBps,
            params.recoveryProfitRatioBps
        );
    }

    function _paidCallbackSelector() internal pure virtual override returns (bytes4) {
        return BullaFactoringV2_2.reconcileSingleInvoice.selector;
    }

    function _vaultAddress() internal view virtual override returns (address) {
        return address(bullaFactoring);
    }

    function _creditModuleAddress() internal view virtual override returns (address) {
        return address(bullaFactoring);
    }

    function _custodyAddress() internal view virtual override returns (address) {
        return address(bullaFactoring);
    }

    function _shareToken() internal view virtual override returns (IERC20Metadata) {
        return IERC20Metadata(address(bullaFactoring));
    }

    function _poolAssetBalance() internal view virtual override returns (uint256) {
        return _poolAsset.balanceOf(address(bullaFactoring));
    }

    function _approveAssetToPool(uint256 amount) internal virtual override returns (bool) {
        return _poolAsset.approve(address(bullaFactoring), amount);
    }

    // ============ Vault: deposits and redemptions ============

    function _deposit(uint256 assets, address receiver) internal virtual override returns (uint256) {
        return bullaFactoring.deposit(assets, receiver);
    }

    function _mintShares(uint256 shares, address receiver) internal virtual override returns (uint256) {
        return bullaFactoring.mint(shares, receiver);
    }

    function _redeem(uint256 shares, address receiver, address owner) internal virtual override returns (uint256) {
        return bullaFactoring.redeem(shares, receiver, owner);
    }

    function _withdraw(uint256 assets, address receiver, address owner) internal virtual override returns (uint256) {
        return bullaFactoring.withdraw(assets, receiver, owner);
    }

    function _maxRedeem() internal view virtual override returns (uint256) {
        return bullaFactoring.maxRedeem();
    }

    function _maxRedeem(address owner) internal view virtual override returns (uint256) {
        return bullaFactoring.maxRedeem(owner);
    }

    function _maxWithdraw(address owner) internal view virtual override returns (uint256) {
        return bullaFactoring.maxWithdraw(owner);
    }

    function _previewDeposit(uint256 assets) internal view virtual override returns (uint256) {
        return bullaFactoring.previewDeposit(assets);
    }

    function _previewRedeem(uint256 shares) internal view virtual override returns (uint256) {
        return bullaFactoring.previewRedeem(shares);
    }

    function _previewWithdraw(uint256 assets) internal view virtual override returns (uint256) {
        return bullaFactoring.previewWithdraw(assets);
    }

    function _convertToAssets(uint256 shares) internal view virtual override returns (uint256) {
        return bullaFactoring.convertToAssets(shares);
    }

    function _convertToShares(uint256 assets) internal view virtual override returns (uint256) {
        return bullaFactoring.convertToShares(assets);
    }

    // ============ Pool accounting ============

    function _totalAssets() internal view virtual override returns (uint256) {
        return bullaFactoring.totalAssets();
    }

    function _pricePerShare() internal view virtual override returns (uint256) {
        return bullaFactoring.pricePerShare();
    }

    function _capitalAccount() internal view virtual override returns (uint256) {
        return bullaFactoring.calculateCapitalAccount();
    }

    function _accruedProfits() internal view virtual override returns (uint256) {
        return bullaFactoring.calculateAccruedProfits();
    }

    function _paidInvoicesGain() internal view virtual override returns (uint256) {
        return bullaFactoring.paidInvoicesGain();
    }

    function _getFundInfo() internal view virtual override returns (PoolTypes.FundInfo memory) {
        IBullaFactoringV2_2.FundInfo memory info = bullaFactoring.getFundInfo();
        return PoolTypes.FundInfo({
            name: info.name,
            creationTimestamp: info.creationTimestamp,
            fundBalance: info.fundBalance,
            deployedCapital: info.deployedCapital,
            capitalAccount: info.capitalAccount,
            price: info.price,
            tokensAvailableForRedemption: info.tokensAvailableForRedemption,
            adminFeeBps: info.adminFeeBps,
            targetYieldBps: info.targetYieldBps
        });
    }

    // ============ Credit module: invoices ============

    function _approveInvoices(PoolTypes.ApproveInvoiceParams[] memory params) internal virtual override {
        IBullaFactoringV2_2.ApproveInvoiceParams[] memory v2Params =
            new IBullaFactoringV2_2.ApproveInvoiceParams[](params.length);
        for (uint256 i = 0; i < params.length; i++) {
            v2Params[i] = IBullaFactoringV2_2.ApproveInvoiceParams({
                invoiceId: params[i].invoiceId,
                targetYieldBps: params[i].targetYieldBps,
                spreadBps: params[i].spreadBps,
                upfrontBps: params[i].upfrontBps,
                initialInvoiceValueOverride: params[i].initialInvoiceValueOverride
            });
        }
        bullaFactoring.approveInvoices(v2Params);
    }

    function _fundInvoices(PoolTypes.FundInvoiceParams[] memory params, address[] memory receiverAddresses)
        internal
        virtual
        override
        returns (uint256[] memory)
    {
        IBullaFactoringV2_2.FundInvoiceParams[] memory v2Params =
            new IBullaFactoringV2_2.FundInvoiceParams[](params.length);
        for (uint256 i = 0; i < params.length; i++) {
            v2Params[i] = IBullaFactoringV2_2.FundInvoiceParams({
                invoiceId: params[i].invoiceId,
                factorerUpfrontBps: params[i].factorerUpfrontBps,
                receiverAddressIndex: params[i].receiverAddressIndex
            });
        }
        return bullaFactoring.fundInvoices(v2Params, receiverAddresses);
    }

    function _unfactor(uint256 invoiceId) internal virtual override {
        bullaFactoring.unfactorInvoice(invoiceId);
    }

    function _reconcile(uint256 invoiceId) internal virtual override {
        bullaFactoring.reconcileSingleInvoice(invoiceId);
    }

    function _previewUnfactor(uint256 invoiceId) internal view virtual override returns (int256) {
        return bullaFactoring.previewUnfactor(invoiceId);
    }

    function _calculateTargetFees(uint256 invoiceId, uint16 factorerUpfrontBps)
        internal
        view
        virtual
        override
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256)
    {
        return bullaFactoring.calculateTargetFees(invoiceId, factorerUpfrontBps);
    }

    function _calculateKickbackAmount(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (uint256, uint256, uint256, uint256)
    {
        return bullaFactoring.calculateKickbackAmount(invoiceId);
    }

    function _approvedInvoices(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (
            bool approved,
            address creditor,
            uint256 validUntil,
            uint256 invoiceDueDate,
            uint256 impairmentDate,
            uint256 fundedTimestamp,
            uint256 fundedAmountGross,
            uint256 fundedAmountNet,
            uint256 initialInvoiceValue,
            uint256 initialPaidAmount,
            uint256 protocolFeeAndInsurancePremium,
            address receiverAddress,
            PoolTypes.FeeParams memory feeParams,
            uint256 perSecondInterestRateRay
        )
    {
        IBullaFactoringV2_2.FeeParams memory v2FeeParams;
        (
            approved,
            creditor,
            validUntil,
            invoiceDueDate,
            impairmentDate,
            fundedTimestamp,
            fundedAmountGross,
            fundedAmountNet,
            initialInvoiceValue,
            initialPaidAmount,
            protocolFeeAndInsurancePremium,
            receiverAddress,
            v2FeeParams,
            perSecondInterestRateRay
        ) = bullaFactoring.approvedInvoices(invoiceId);
        feeParams = PoolTypes.FeeParams({
            targetYieldBps: v2FeeParams.targetYieldBps,
            spreadBps: v2FeeParams.spreadBps,
            upfrontBps: v2FeeParams.upfrontBps,
            protocolFeeBps: v2FeeParams.protocolFeeBps,
            adminFeeBps: v2FeeParams.adminFeeBps,
            impairmentGrossGainBps: v2FeeParams.impairmentGrossGainBps,
            recoveryProfitRatioBps: v2FeeParams.recoveryProfitRatioBps
        });
    }

    function _originalCreditor(uint256 invoiceId) internal view virtual override returns (address) {
        return bullaFactoring.originalCreditors(invoiceId);
    }

    function _getActiveInvoices() internal view virtual override returns (uint256[] memory) {
        return bullaFactoring.getActiveInvoices();
    }

    function _getActiveInvoicesCount() internal view virtual override returns (uint256) {
        return bullaFactoring.getActiveInvoicesCount();
    }

    function _activeInvoicesVersion() internal view virtual override returns (uint256) {
        return bullaFactoring.activeInvoicesVersion();
    }

    function _viewPoolStatus(uint256 offset, uint256 limit)
        internal
        view
        virtual
        override
        returns (uint256[] memory, bool)
    {
        return bullaFactoring.viewPoolStatus(offset, limit);
    }

    // ============ Fees ============

    function _protocolFeeBalance() internal view virtual override returns (uint256) {
        return bullaFactoring.protocolFeeBalance();
    }

    function _adminFeeBalance() internal view virtual override returns (uint256) {
        return bullaFactoring.adminFeeBalance();
    }

    function _protocolFeeBps() internal view virtual override returns (uint16) {
        return bullaFactoring.protocolFeeBps();
    }

    function _adminFeeBps() internal view virtual override returns (uint16) {
        return bullaFactoring.adminFeeBps();
    }

    function _withdrawProtocolFees() internal virtual override {
        bullaFactoring.withdrawProtocolFees();
    }

    function _withdrawAdminFeesAndSpreadGains() internal virtual override {
        bullaFactoring.withdrawAdminFeesAndSpreadGains();
    }

    // ============ Configuration ============

    function _poolOwner() internal view virtual override returns (address) {
        return bullaFactoring.owner();
    }

    function _poolUnderwriter() internal view virtual override returns (address) {
        return bullaFactoring.underwriter();
    }

    function _targetYieldBps() internal view virtual override returns (uint16) {
        return bullaFactoring.targetYieldBps();
    }

    function _approvalDuration() internal view virtual override returns (uint256) {
        return bullaFactoring.approvalDuration();
    }

    function _gracePeriodDays() internal view virtual override returns (uint256) {
        return bullaFactoring.gracePeriodDays();
    }

    function _invoiceProviderAdapter() internal view virtual override returns (IInvoiceProviderAdapterV2) {
        return IInvoiceProviderAdapterV2(address(bullaFactoring.invoiceProviderAdapter()));
    }

    function _redeemPermissions() internal view virtual override returns (Permissions) {
        return Permissions(address(bullaFactoring.redeemPermissions()));
    }

    function _setProtocolFeeBps(uint16 newProtocolFeeBps) internal virtual override {
        bullaFactoring.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _setAdminFeeBps(uint16 newAdminFeeBps) internal virtual override {
        bullaFactoring.setAdminFeeBps(newAdminFeeBps);
    }

    function _setBullaDaoAddress(address newBullaDao) internal virtual override {
        bullaFactoring.setBullaDaoAddress(newBullaDao);
    }

    function _setUnderwriter(address newUnderwriter) internal virtual override {
        bullaFactoring.setUnderwriter(newUnderwriter);
    }

    function _setTargetYield(uint16 newTargetYieldBps) internal virtual override {
        bullaFactoring.setTargetYield(newTargetYieldBps);
    }

    function _setApprovalDuration(uint256 duration) internal virtual override {
        bullaFactoring.setApprovalDuration(duration);
    }

    function _setGracePeriodDays(uint256 days_) internal virtual override {
        bullaFactoring.setGracePeriodDays(days_);
    }

    function _setDepositPermissions(address newDepositPermissions) internal virtual override {
        bullaFactoring.setDepositPermissions(newDepositPermissions);
    }

    function _setRedeemPermissions(address newRedeemPermissions) internal virtual override {
        bullaFactoring.setRedeemPermissions(newRedeemPermissions);
    }

    function _setFactoringPermissions(address newFactoringPermissions) internal virtual override {
        bullaFactoring.setFactoringPermissions(newFactoringPermissions);
    }

    // ============ Redemption queue ============

    function _redemptionQueue() internal view virtual override returns (address) {
        return address(bullaFactoring.getRedemptionQueue());
    }

    function _isRedemptionQueueEmpty() internal view virtual override returns (bool) {
        return bullaFactoring.getRedemptionQueue().isQueueEmpty();
    }

    function _processRedemptionQueue() internal virtual override {
        bullaFactoring.processRedemptionQueue();
    }

    function _setRedemptionQueue(address newRedemptionQueue) internal virtual override {
        bullaFactoring.setRedemptionQueue(newRedemptionQueue);
    }

    // ============ V2.2 only: insurance and insurer-driven impairment ============

    function _insurer() internal view virtual override returns (address) {
        return bullaFactoring.insurer();
    }

    function _insuranceBalance() internal view virtual override returns (uint256) {
        return bullaFactoring.insuranceBalance();
    }

    function _insuranceFeeBps() internal view virtual override returns (uint16) {
        return bullaFactoring.insuranceFeeBps();
    }

    function _impairmentGrossGainBps() internal view virtual override returns (uint16) {
        return bullaFactoring.impairmentGrossGainBps();
    }

    function _recoveryProfitRatioBps() internal view virtual override returns (uint16) {
        return bullaFactoring.recoveryProfitRatioBps();
    }

    function _impairmentLosses() internal view virtual override returns (uint256) {
        return bullaFactoring.impairmentLosses();
    }

    function _impairedInvoices(uint256 index) internal view virtual override returns (uint256) {
        return bullaFactoring.impairedInvoices(index);
    }

    function _impairmentInfo(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (bool, uint256, uint256, uint256)
    {
        return bullaFactoring.impairmentInfo(invoiceId);
    }

    function _previewImpair(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        return bullaFactoring.previewImpair(invoiceId);
    }

    function _impairInvoice(uint256 invoiceId) internal virtual override {
        bullaFactoring.impairInvoice(invoiceId);
    }

    function _setInsurer(address newInsurer) internal virtual override {
        bullaFactoring.setInsurer(newInsurer);
    }

    function _setInsuranceParams(uint16 insuranceFeeBps, uint16 impairmentGrossGainBps, uint16 recoveryProfitRatioBps)
        internal
        virtual
        override
    {
        bullaFactoring.setInsuranceParams(insuranceFeeBps, impairmentGrossGainBps, recoveryProfitRatioBps);
    }

    function _withdrawInsuranceBalance() internal virtual override {
        bullaFactoring.withdrawInsuranceBalance();
    }
}
