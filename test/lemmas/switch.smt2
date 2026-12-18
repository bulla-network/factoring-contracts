; WTF-17, WTF-18: a switch of tranche. `burned` shares of a source tranche with `supply`
; shares and capital `capital` move `moved = realizedValue(burned, supply, capital)`. On the
; destination side a switch is a deposit of `moved + accruedMoved` at the deposit price, so
; the deposit properties of WaterfallMathProperties.t.sol cover it: the destination's deposit
; price does not fall, and the shares minted are worth at most the value moved. The last
; section proves that switchTranche is exactly that: the realized value on the source side, a
; deposit on the destination side.
(declare-const burned Int) (declare-const supply Int) (declare-const capital Int)
(assert (and (>= burned 0) (<= burned supply) (> supply 0) (>= capital 0)))
(echo "expect sat: the hypotheses can hold") (check-sat)

(define-fun moved () Int (realizedValue burned supply capital))

(echo "expect unsat: the capital moved is not negative")
(push) (assert (not (>= moved 0))) (check-sat) (pop) (assert (>= moved 0))
(echo "expect unsat: step, moved * supply <= burned * capital")
(push) (assert (not (<= (* moved supply) (* burned capital)))) (check-sat) (pop)
(assert (<= (* moved supply) (* burned capital)))
(echo "expect unsat: step, burned * capital <= supply * capital")
(push) (assert (not (<= (* burned capital) (* supply capital)))) (check-sat) (pop)
(assert (<= (* burned capital) (* supply capital)))
(echo "expect unsat: the capital moved is at most the source's capital, so the subtraction never underflows")
(push) (assert (not (<= moved capital))) (check-sat) (pop)
(echo "expect unsat: the source's realized price does not fall: (capital - moved) * supply >= capital * (supply - burned)")
(push) (assert (not (>= (* (- capital moved) supply) (* capital (- supply burned))))) (check-sat) (pop)
(echo "expect unsat: burning the whole supply moves the whole capital")
(push) (assert (not (= (realizedValue supply supply capital) capital))) (check-sat) (pop)

; ---- switchTranche itself, in either direction and for any number of shares asked for.
;      `S` and `J` are the two capitals, `capital` is the one of the source tranche, and
;      `burned` is the number of shares asked for, capped at the supply.
(declare-const toJunior Bool) (declare-const asked Int) (declare-const destinationSupply Int)
(declare-const S Int) (declare-const J Int)
(declare-const accrued Int) (declare-const k Int) (declare-const expected Int)
(assert (and (>= asked 0) (>= destinationSupply 0) (>= S 0) (>= J 0) (>= accrued 0) (>= k 0) (>= expected 0)))
(assert (= burned (ite (< asked supply) asked supply)))
(assert (= capital (ite toJunior S J)))
(define-fun capitalMoved () Int
  (switchTranche.capitalMoved toJunior asked supply destinationSupply S J accrued k expected))
(define-fun accruedMoved () Int
  (switchTranche.accruedMoved toJunior asked supply destinationSupply S J accrued k expected))
(define-fun sharesMinted () Int
  (switchTranche.sharesMinted toJunior asked supply destinationSupply S J accrued k expected))
(echo "expect unsat: switchTranche moves the realized value of the shares burned")
(push) (assert (not (= capitalMoved moved))) (check-sat) (pop) (assert (= capitalMoved moved))
(echo "expect unsat: switchTranche moves at most the capital of the source tranche")
(push) (assert (not (and (>= capitalMoved 0) (<= capitalMoved (ite toJunior S J))))) (check-sat) (pop)
(echo "expect unsat: switchTranche mints what a deposit of capitalMoved + accruedMoved mints, at the destination's deposit price before the move")
(push) (assert (not (= sharesMinted
  (sharesForValue.shares (+ capitalMoved accruedMoved) destinationSupply
    (depositPriceNumerator (ite toJunior J S)
      (ite toJunior (splitInterest.junior accrued S J k) (splitInterest.senior accrued S J k))
      expected))))) (check-sat) (pop)
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
