; GENERATED FILE. DO NOT EDIT.
;
;   source      contracts/libraries/WaterfallMath.sol
;   generator   test/lemmas/generate-model.ts
;   regenerate  make lemmas_model
;
; `make test`, which runs on every pull request, and `make lemmas` fail when this file is not exactly
; what the generator writes from the source.
;
; The formulas of WaterfallMath over the integers, one `define-fun` for each value a function returns:
;   f          the value of a function that returns one value
;   f.name     the return value `name`, or the field `name` of the struct the function returns
; A struct parameter is one parameter for each field, named `parameter.field`.
;
; `div` is the integer division rounded down and `mod` its remainder, which is what the EVM computes for
; unsigned operands. Solidity 0.8 reverts when an addition, a subtraction or a multiplication leaves
; [0, 2**256) and when a divisor is zero, so a call that returns has computed exactly these integer
; formulas (bounds.smt2 proves that a call within the input bounds of the library does return). A lemma
; proved on this file therefore holds for every input of the Solidity function on which it does not revert.
;
; check.ts puts this file in front of every lemma file.

(define-fun BPS () Int 10000)
; type(uint256).max
(define-fun MAX_UINT256 () Int 115792089237316195423570985008687907853269984665640564039457584007913129639935)
; `a >> n` is `(div a (pow2 n))`: the division by 2**n, rounded down. `pow2 n` stands for 2**n and is
; left without a definition: a lemma states the facts about powers of two that it uses.
(declare-fun pow2 (Int) Int)

; ---- function splitLoss(uint256 loss, uint256 juniorCapital) returns (LossSplit memory split)
(define-fun splitLoss.junior ((loss Int) (juniorCapital Int)) Int
  (ite (< loss juniorCapital) loss juniorCapital))
(define-fun splitLoss.senior ((loss Int) (juniorCapital Int)) Int
  (let ((split.junior (ite (< loss juniorCapital) loss juniorCapital))) (- loss split.junior)))

; ---- function splitInterest(uint256 interest, uint256 seniorCapital, uint256 juniorCapital,
;      uint256 riskTransferBps) returns (uint256 senior, uint256 junior)
(define-fun splitInterest.senior
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int))
  Int
  (ite (> seniorCapital 0)
    (let ((k (ite (< riskTransferBps BPS) riskTransferBps BPS)))
    (let ((proRata (div (* interest seniorCapital) (+ seniorCapital juniorCapital))))
    (div (* proRata (- BPS k)) BPS)))
    0))
(define-fun splitInterest.junior
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int))
  Int
  (let ((senior (ite (> seniorCapital 0)
                  (let ((k (ite (< riskTransferBps BPS) riskTransferBps BPS)))
                  (let ((proRata (div (* interest seniorCapital) (+ seniorCapital juniorCapital))))
                  (div (* proRata (- BPS k)) BPS)))
                  0)))
  (- interest senior)))

; ---- function splitRecovery(uint256 recovered, uint256 seniorCapital, uint256 juniorCapital,
;      uint256 seniorLoss, uint256 juniorLoss, uint256 riskTransferBps) returns (RecoverySplit
;      memory split)
(define-fun splitRecovery.senior
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  (ite (< recovered seniorLoss) recovered seniorLoss))
(define-fun splitRecovery.junior
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  (let ((split.senior (ite (< recovered seniorLoss) recovered seniorLoss)))
  (let ((rest (- recovered split.senior))) (ite (< rest juniorLoss) rest juniorLoss))))
(define-fun splitRecovery.surplus
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  (let ((split.senior (ite (< recovered seniorLoss) recovered seniorLoss)))
  (let ((rest (- recovered split.senior)))
  (let ((split.junior (ite (< rest juniorLoss) rest juniorLoss))) (- rest split.junior)))))
(define-fun splitRecovery.surplusSplit.senior
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  (let ((split.senior (ite (< recovered seniorLoss) recovered seniorLoss)))
  (let ((rest (- recovered split.senior)))
  (let ((split.junior (ite (< rest juniorLoss) rest juniorLoss)))
  (let ((split.surplus (- rest split.junior)))
  (ite (> split.surplus 0)
    (splitInterest.senior split.surplus
      (+ seniorCapital split.senior)
      (+ juniorCapital split.junior)
      riskTransferBps)
    0))))))
(define-fun splitRecovery.surplusSplit.junior
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  (let ((split.senior (ite (< recovered seniorLoss) recovered seniorLoss)))
  (let ((rest (- recovered split.senior)))
  (let ((split.junior (ite (< rest juniorLoss) rest juniorLoss)))
  (let ((split.surplus (- rest split.junior)))
  (ite (> split.surplus 0)
    (splitInterest.junior split.surplus
      (+ seniorCapital split.senior)
      (+ juniorCapital split.junior)
      riskTransferBps)
    0))))))
(define-fun splitRecovery.surplusSplit.redirected
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  0)
(define-fun splitRecovery.surplusSplit.restored
  ((recovered Int) (seniorCapital Int) (juniorCapital Int) (seniorLoss Int) (juniorLoss Int)
   (riskTransferBps Int))
  Int
  0)

; ---- function routeInterest(uint256 interest, uint256 seniorCapital, uint256 juniorCapital,
;      uint256 riskTransferBps, uint256 seniorLoss, bool inAsset) returns (InterestSplit memory
;      split)
(define-fun routeInterest.senior
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int) (seniorLoss Int)
   (inAsset Bool))
  Int
  (splitInterest.senior interest seniorCapital juniorCapital riskTransferBps))
(define-fun routeInterest.junior
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int) (seniorLoss Int)
   (inAsset Bool))
  Int
  (let ((juniorPart (splitInterest.junior interest seniorCapital juniorCapital riskTransferBps)))
  (let ((split.redirected (ite (> seniorLoss 0)
                            (ite inAsset
                              (ite (< juniorPart seniorLoss) juniorPart seniorLoss)
                              juniorPart)
                            0)))
  (- juniorPart split.redirected))))
(define-fun routeInterest.redirected
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int) (seniorLoss Int)
   (inAsset Bool))
  Int
  (let ((juniorPart (splitInterest.junior interest seniorCapital juniorCapital riskTransferBps)))
  (ite (> seniorLoss 0)
    (ite inAsset (ite (< juniorPart seniorLoss) juniorPart seniorLoss) juniorPart)
    0)))
(define-fun routeInterest.restored
  ((interest Int) (seniorCapital Int) (juniorCapital Int) (riskTransferBps Int) (seniorLoss Int)
   (inAsset Bool))
  Int
  (let ((juniorPart (splitInterest.junior interest seniorCapital juniorCapital riskTransferBps)))
  (ite (> seniorLoss 0) (ite inAsset (ite (< juniorPart seniorLoss) juniorPart seniorLoss) 0) 0)))

; ---- function returnCapital(ReturnInput memory input) returns (ReturnResult memory result)
(define-fun returnCapital.loss
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (ite (> input.drawnClosed input.principalReturned)
    (- input.drawnClosed input.principalReturned)
    0))
(define-fun returnCapital.lossSplit.junior
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (splitLoss.junior result.loss input.juniorCapital)))
(define-fun returnCapital.lossSplit.senior
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (splitLoss.senior result.loss input.juniorCapital)))
(define-fun returnCapital.interest.senior
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (let ((result.lossSplit.junior (splitLoss.junior result.loss input.juniorCapital))
        (result.lossSplit.senior (splitLoss.senior result.loss input.juniorCapital)))
  (let ((seniorAfterLoss (ite (> input.seniorCapital result.lossSplit.senior)
                           (- input.seniorCapital result.lossSplit.senior)
                           0)))
  (routeInterest.senior input.realizedInterest
    seniorAfterLoss
    (- input.juniorCapital result.lossSplit.junior)
    input.riskTransferBps
    (+ input.seniorLoss result.lossSplit.senior)
    input.interestInAsset)))))
(define-fun returnCapital.interest.junior
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (let ((result.lossSplit.junior (splitLoss.junior result.loss input.juniorCapital))
        (result.lossSplit.senior (splitLoss.senior result.loss input.juniorCapital)))
  (let ((seniorAfterLoss (ite (> input.seniorCapital result.lossSplit.senior)
                           (- input.seniorCapital result.lossSplit.senior)
                           0)))
  (routeInterest.junior input.realizedInterest
    seniorAfterLoss
    (- input.juniorCapital result.lossSplit.junior)
    input.riskTransferBps
    (+ input.seniorLoss result.lossSplit.senior)
    input.interestInAsset)))))
(define-fun returnCapital.interest.redirected
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (let ((result.lossSplit.junior (splitLoss.junior result.loss input.juniorCapital))
        (result.lossSplit.senior (splitLoss.senior result.loss input.juniorCapital)))
  (let ((seniorAfterLoss (ite (> input.seniorCapital result.lossSplit.senior)
                           (- input.seniorCapital result.lossSplit.senior)
                           0)))
  (routeInterest.redirected input.realizedInterest
    seniorAfterLoss
    (- input.juniorCapital result.lossSplit.junior)
    input.riskTransferBps
    (+ input.seniorLoss result.lossSplit.senior)
    input.interestInAsset)))))
(define-fun returnCapital.interest.restored
  ((input.drawnClosed Int) (input.principalReturned Int) (input.realizedInterest Int)
   (input.seniorCapital Int) (input.juniorCapital Int) (input.seniorLoss Int)
   (input.riskTransferBps Int) (input.interestInAsset Bool))
  Int
  (let ((result.loss (ite (> input.drawnClosed input.principalReturned)
                       (- input.drawnClosed input.principalReturned)
                       0)))
  (let ((result.lossSplit.junior (splitLoss.junior result.loss input.juniorCapital))
        (result.lossSplit.senior (splitLoss.senior result.loss input.juniorCapital)))
  (let ((seniorAfterLoss (ite (> input.seniorCapital result.lossSplit.senior)
                           (- input.seniorCapital result.lossSplit.senior)
                           0)))
  (routeInterest.restored input.realizedInterest
    seniorAfterLoss
    (- input.juniorCapital result.lossSplit.junior)
    input.riskTransferBps
    (+ input.seniorLoss result.lossSplit.senior)
    input.interestInAsset)))))

; ---- function expectedRecoveryOfLoss(uint256 loss, uint256 recoveryStartBps) returns (uint256)
(define-fun expectedRecoveryOfLoss ((loss Int) (recoveryStartBps Int)) Int
  (let ((bps (ite (< recoveryStartBps BPS) recoveryStartBps BPS))) (div (* loss bps) BPS)))

; ---- function expectedRecoveryAfter(uint256 expectedNow, uint256 added, uint256 restored) returns
;      (uint256)
(define-fun expectedRecoveryAfter ((expectedNow Int) (added Int) (restored Int)) Int
  (let ((grown (+ expectedNow added))) (ite (> grown restored) (- grown restored) 0)))

; ---- function fadeExpectedRecovery(uint256 figure, uint256 fixedAt, uint256 at, uint256 creation,
;      uint256 halfLife) returns (uint256)
(define-fun fadeExpectedRecovery
  ((figure Int) (fixedAt Int) (at Int) (creation Int) (halfLife Int))
  Int
  (ite (= halfLife 0)
    0
    (ite (or (<= at fixedAt) (= figure 0))
      figure
      (let ((fromStart (ite (> fixedAt creation) (- fixedAt creation) 0)))
      (let ((toEnd (ite (> at creation) (- at creation) 0)))
      (let ((periods (- (div toEnd halfLife) (div fromStart halfLife))))
      (let ((faded (div (* figure (- (* 2 halfLife) (mod toEnd halfLife)))
                     (- (* 2 halfLife) (mod fromStart halfLife)))))
      (div faded (pow2 periods)))))))))

; ---- function realizedValue(uint256 shares, uint256 supply, uint256 capital) returns (uint256)
(define-fun realizedValue ((shares Int) (supply Int) (capital Int)) Int
  (ite (= supply 0) 0 (div (* shares capital) supply)))

; ---- function sharesForRealizedValue(uint256 value, uint256 supply, uint256 capital) returns
;      (uint256)
(define-fun sharesForRealizedValue ((value Int) (supply Int) (capital Int)) Int
  (ite (= supply 0) value (ite (= capital 0) 0 (div (* value supply) capital))))

; ---- function depositPriceNumerator(uint256 capital, uint256 accruedProfits, uint256
;      expectedRecovery) returns (uint256)
(define-fun depositPriceNumerator ((capital Int) (accruedProfits Int) (expectedRecovery Int)) Int
  (+ (+ capital accruedProfits) expectedRecovery))

; ---- function sharesForValue(uint256 value, uint256 supply, uint256 depositPriceNumerator_)
;      returns (uint256 shares, bool priced)
(define-fun sharesForValue.shares ((value Int) (supply Int) (depositPriceNumerator_ Int)) Int
  (ite (= supply 0)
    value
    (ite (= depositPriceNumerator_ 0) 0 (div (* value supply) depositPriceNumerator_))))
(define-fun sharesForValue.priced ((value Int) (supply Int) (depositPriceNumerator_ Int)) Bool
  (ite (= supply 0) true (ite (= depositPriceNumerator_ 0) false true)))

; ---- function valueForShares(uint256 shares, uint256 supply, uint256 depositPriceNumerator_)
;      returns (uint256 value, bool priced)
(define-fun valueForShares.value ((shares Int) (supply Int) (depositPriceNumerator_ Int)) Int
  (ite (= supply 0)
    shares
    (ite (= depositPriceNumerator_ 0)
      0
      (let ((product (* shares depositPriceNumerator_)))
      (+ (div product supply) (ite (= (mod product supply) 0) 0 1))))))
(define-fun valueForShares.priced ((shares Int) (supply Int) (depositPriceNumerator_ Int)) Bool
  (ite (= supply 0) true (ite (= depositPriceNumerator_ 0) false true)))

; ---- function switchTranche(SwitchInput memory input) returns (SwitchResult memory result)
(define-fun switchTranche.capitalMoved
  ((input.toJunior Bool) (input.sharesBurned Int) (input.sourceSupply Int)
   (input.destinationSupply Int) (input.seniorCapital Int) (input.juniorCapital Int)
   (input.accruedInterest Int) (input.riskTransferBps Int) (input.destinationExpectedRecovery Int))
  Int
  (let ((sourceCapital (ite input.toJunior input.seniorCapital input.juniorCapital)))
  (let ((burned (ite (< input.sharesBurned input.sourceSupply)
                  input.sharesBurned
                  input.sourceSupply)))
  (realizedValue burned input.sourceSupply sourceCapital))))
(define-fun switchTranche.accruedMoved
  ((input.toJunior Bool) (input.sharesBurned Int) (input.sourceSupply Int)
   (input.destinationSupply Int) (input.seniorCapital Int) (input.juniorCapital Int)
   (input.accruedInterest Int) (input.riskTransferBps Int) (input.destinationExpectedRecovery Int))
  Int
  (let ((sourceCapital (ite input.toJunior input.seniorCapital input.juniorCapital)))
  (let ((burned (ite (< input.sharesBurned input.sourceSupply)
                  input.sharesBurned
                  input.sourceSupply)))
  (let ((result.capitalMoved (realizedValue burned input.sourceSupply sourceCapital)))
  (let ((seniorAccrued (splitInterest.senior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps))
        (juniorAccrued (splitInterest.junior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps)))
  (let ((seniorAfter input.seniorCapital))
  (let ((juniorAfter input.juniorCapital))
  (let ((seniorAfter (ite input.toJunior
                       (- seniorAfter result.capitalMoved)
                       (+ seniorAfter result.capitalMoved)))
        (juniorAfter (ite input.toJunior
                       (+ juniorAfter result.capitalMoved)
                       (- juniorAfter result.capitalMoved))))
  (let ((seniorAccruedAfter (splitInterest.senior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps))
        (juniorAccruedAfter (splitInterest.junior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps)))
  (ite input.toJunior
    (ite (> juniorAccruedAfter juniorAccrued) (- juniorAccruedAfter juniorAccrued) 0)
    (ite (> seniorAccruedAfter seniorAccrued) (- seniorAccruedAfter seniorAccrued) 0)))))))))))
(define-fun switchTranche.sharesMinted
  ((input.toJunior Bool) (input.sharesBurned Int) (input.sourceSupply Int)
   (input.destinationSupply Int) (input.seniorCapital Int) (input.juniorCapital Int)
   (input.accruedInterest Int) (input.riskTransferBps Int) (input.destinationExpectedRecovery Int))
  Int
  (let ((sourceCapital (ite input.toJunior input.seniorCapital input.juniorCapital)))
  (let ((burned (ite (< input.sharesBurned input.sourceSupply)
                  input.sharesBurned
                  input.sourceSupply)))
  (let ((result.capitalMoved (realizedValue burned input.sourceSupply sourceCapital)))
  (let ((seniorAccrued (splitInterest.senior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps))
        (juniorAccrued (splitInterest.junior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps)))
  (let ((seniorAfter input.seniorCapital))
  (let ((juniorAfter input.juniorCapital))
  (let ((seniorAfter (ite input.toJunior
                       (- seniorAfter result.capitalMoved)
                       (+ seniorAfter result.capitalMoved)))
        (juniorAfter (ite input.toJunior
                       (+ juniorAfter result.capitalMoved)
                       (- juniorAfter result.capitalMoved))))
  (let ((seniorAccruedAfter (splitInterest.senior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps))
        (juniorAccruedAfter (splitInterest.junior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps)))
  (let ((destinationCapital (ite input.toJunior input.juniorCapital input.seniorCapital))
        (destinationAccrued (ite input.toJunior juniorAccrued seniorAccrued))
        (result.accruedMoved (ite input.toJunior
                               (ite (> juniorAccruedAfter juniorAccrued)
                                 (- juniorAccruedAfter juniorAccrued)
                                 0)
                               (ite (> seniorAccruedAfter seniorAccrued)
                                 (- seniorAccruedAfter seniorAccrued)
                                 0))))
  (sharesForValue.shares (+ result.capitalMoved result.accruedMoved)
    input.destinationSupply
    (depositPriceNumerator destinationCapital destinationAccrued input.destinationExpectedRecovery))))))))))))
(define-fun switchTranche.priced
  ((input.toJunior Bool) (input.sharesBurned Int) (input.sourceSupply Int)
   (input.destinationSupply Int) (input.seniorCapital Int) (input.juniorCapital Int)
   (input.accruedInterest Int) (input.riskTransferBps Int) (input.destinationExpectedRecovery Int))
  Bool
  (let ((sourceCapital (ite input.toJunior input.seniorCapital input.juniorCapital)))
  (let ((burned (ite (< input.sharesBurned input.sourceSupply)
                  input.sharesBurned
                  input.sourceSupply)))
  (let ((result.capitalMoved (realizedValue burned input.sourceSupply sourceCapital)))
  (let ((seniorAccrued (splitInterest.senior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps))
        (juniorAccrued (splitInterest.junior input.accruedInterest
                         input.seniorCapital
                         input.juniorCapital
                         input.riskTransferBps)))
  (let ((seniorAfter input.seniorCapital))
  (let ((juniorAfter input.juniorCapital))
  (let ((seniorAfter (ite input.toJunior
                       (- seniorAfter result.capitalMoved)
                       (+ seniorAfter result.capitalMoved)))
        (juniorAfter (ite input.toJunior
                       (+ juniorAfter result.capitalMoved)
                       (- juniorAfter result.capitalMoved))))
  (let ((seniorAccruedAfter (splitInterest.senior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps))
        (juniorAccruedAfter (splitInterest.junior input.accruedInterest
                              seniorAfter
                              juniorAfter
                              input.riskTransferBps)))
  (let ((destinationCapital (ite input.toJunior input.juniorCapital input.seniorCapital))
        (destinationAccrued (ite input.toJunior juniorAccrued seniorAccrued))
        (result.accruedMoved (ite input.toJunior
                               (ite (> juniorAccruedAfter juniorAccrued)
                                 (- juniorAccruedAfter juniorAccrued)
                                 0)
                               (ite (> seniorAccruedAfter seniorAccrued)
                                 (- seniorAccruedAfter seniorAccrued)
                                 0))))
  (sharesForValue.priced (+ result.capitalMoved result.accruedMoved)
    input.destinationSupply
    (depositPriceNumerator destinationCapital destinationAccrued input.destinationExpectedRecovery))))))))))))

; ---- function juniorMinimumMet(uint256 juniorCapital, uint256 drawnCapital, uint256
;      minJuniorRatioBps) returns (bool)
(define-fun juniorMinimumMet ((juniorCapital Int) (drawnCapital Int) (minJuniorRatioBps Int)) Bool
  (>= (* juniorCapital BPS) (* minJuniorRatioBps drawnCapital)))

; ---- function juniorRatioBps(uint256 juniorCapital, uint256 drawnCapital) returns (uint256)
(define-fun juniorRatioBps ((juniorCapital Int) (drawnCapital Int)) Int
  (ite (= drawnCapital 0) MAX_UINT256 (div (* juniorCapital BPS) drawnCapital)))

; ---- function juniorCoverHeadroom(uint256 juniorCapital, uint256 drawnCapital, uint256
;      minJuniorRatioBps) returns (uint256)
(define-fun juniorCoverHeadroom ((juniorCapital Int) (drawnCapital Int) (minJuniorRatioBps Int)) Int
  (ite (= minJuniorRatioBps 0)
    MAX_UINT256
    (let ((coverable (div (* juniorCapital BPS) minJuniorRatioBps)))
    (ite (> coverable drawnCapital) (- coverable drawnCapital) 0))))

; ---- function juniorReleasable(uint256 juniorCapital, uint256 drawnCapital, uint256
;      minJuniorRatioBps) returns (uint256)
(define-fun juniorReleasable ((juniorCapital Int) (drawnCapital Int) (minJuniorRatioBps Int)) Int
  (let ((product (* minJuniorRatioBps drawnCapital)))
  (let ((kept (+ (div product BPS) (ite (= (mod product BPS) 0) 0 1))))
  (ite (> juniorCapital kept) (- juniorCapital kept) 0))))
