; The formulas of contracts/libraries/WaterfallMath.sol over the integers.
;
; Each function below is the Solidity function of the same name, written with the integer
; operations of SMT-LIB: `div` is the integer division rounded down and `mod` its remainder,
; which is what the EVM computes for unsigned operands. Solidity 0.8 reverts when an
; addition, a subtraction or a multiplication leaves [0, 2**256), so a call that returns has
; computed exactly these integer formulas (bounds.smt2 proves that a call within the input
; bounds of the library does return). A lemma proved here therefore holds for every input of
; the Solidity function on which it does not revert.
;
; check.ts puts this file in front of every lemma file.

(define-fun BPS () Int 10000)
(define-fun min2 ((a Int) (b Int)) Int (ite (< a b) a b))
(define-fun monus ((a Int) (b Int)) Int (ite (> a b) (- a b) 0))

; ---- splitInterest: senior = floor(floor(i * s / (s + j)) * (BPS - k) / BPS), junior = i - senior
(define-fun proRata ((i Int) (s Int) (j Int)) Int (div (* i s) (+ s j)))
(define-fun seniorInterest ((i Int) (s Int) (j Int) (k Int)) Int
  (ite (> s 0) (div (* (proRata i s j) (- BPS (min2 k BPS))) BPS) 0))
(define-fun juniorInterest ((i Int) (s Int) (j Int) (k Int)) Int (- i (seniorInterest i s j k)))

; ---- expectedRecoveryOfLoss
(define-fun expectedRecoveryOfLoss ((loss Int) (bps Int)) Int (div (* loss (min2 bps BPS)) BPS))

; ---- realizedValue, sharesForValue, valueForShares
(define-fun realizedValue ((shares Int) (supply Int) (capital Int)) Int
  (ite (= supply 0) 0 (div (* shares capital) supply)))
(define-fun sharesForValue ((value Int) (supply Int) (dv Int)) Int
  (ite (= supply 0) value (ite (= dv 0) 0 (div (* value supply) dv))))
(define-fun valueForShares ((shares Int) (supply Int) (dv Int)) Int
  (ite (= supply 0) shares
  (ite (= dv 0) 0
       (+ (div (* shares dv) supply) (ite (= (mod (* shares dv) supply) 0) 0 1)))))

; ---- the Junior minimum
(define-fun juniorMinimumMet ((j Int) (d Int) (m Int)) Bool (>= (* j BPS) (* m d)))
(define-fun coverable ((j Int) (m Int)) Int (div (* j BPS) m))
; juniorCoverHeadroom for m > 0 (it returns type(uint256).max for m == 0)
(define-fun juniorCoverHeadroom ((j Int) (d Int) (m Int)) Int (monus (coverable j m) d))
(define-fun juniorKept ((d Int) (m Int)) Int
  (+ (div (* m d) BPS) (ite (= (mod (* m d) BPS) 0) 0 1)))
(define-fun juniorReleasable ((j Int) (d Int) (m Int)) Int (monus j (juniorKept d m)))
