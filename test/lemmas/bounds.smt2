; WTF-16: within the input bounds of the library no operation leaves [0, 2**256), so no call
; reverts on overflow, on underflow or on a division by zero. The bounds, as stated in
; WaterfallMath.sol: every amount is below 2**128; a bps argument is below 2**16; a half-life
; and a timestamp are below 2**64. The subtractions are covered where the amounts are proved:
; interest.smt2 (junior = interest - senior), switch.smt2 (capital - capitalMoved),
; expected-recovery.smt2 (the two divisors of the fade are above H).
(define-fun W128 () Int 340282366920938463463374607431768211456)
(define-fun W256 () Int 115792089237316195423570985008687907853269984665640564039457584007913129639936)
(define-fun W64 () Int 18446744073709551616)
(define-fun W16 () Int 65536)
(declare-const a Int) (declare-const b Int) (declare-const c Int)
(declare-const bps Int) (declare-const H Int) (declare-const r Int)
(assert (and (>= a 0) (< a W128) (>= b 0) (< b W128) (>= c 0) (< c W128)))
(assert (and (>= bps 0) (< bps W16) (> H 0) (< H W64) (>= r 0) (< r H)))
(echo "expect sat: the hypotheses can hold") (check-sat)

; ---- a product of two amounts: interest * S, shares * capital, value * supply,
;      shares * depositPriceNumerator
(echo "expect unsat: step, a * b <= (2**128 - 1) * b")
(push) (assert (not (<= (* a b) (* (- W128 1) b)))) (check-sat) (pop)
(assert (<= (* a b) (* (- W128 1) b)))
(echo "expect unsat: the product of two amounts is below 2**256")
(push) (assert (not (< (* a b) W256))) (check-sat) (pop)

; ---- an amount times a bps figure: proRata * (10_000 - k), loss * bps, J * 10_000, m * D
(echo "expect unsat: step, a * bps <= a * 2**16")
(push) (assert (not (<= (* a bps) (* a W16)))) (check-sat) (pop)
(assert (<= (* a bps) (* a W16)))
(echo "expect unsat: an amount times a bps figure is below 2**256")
(push) (assert (not (< (* a bps) W256))) (check-sat) (pop)
(echo "expect unsat: an amount times 10_000 is below 2**256")
(push) (assert (not (< (* a BPS) W256))) (check-sat) (pop)

; ---- the fade: figure * (2H - r), with r the rest of a division by H
(echo "expect unsat: step, a * (2H - r) <= a * 2**65")
(push) (assert (not (<= (* a (- (* 2 H) r)) (* a (* 2 W64))))) (check-sat) (pop)
(assert (<= (* a (- (* 2 H) r)) (* a (* 2 W64))))
(echo "expect unsat: the product of the fade is below 2**256, and 2H does not overflow")
(push) (assert (not (and (< (* a (- (* 2 H) r)) W256) (< (* 2 H) W256)))) (check-sat) (pop)

; ---- sums of up to three amounts: S + J, a loss added to a loss, depositPriceNumerator. Where a sum
;      is then multiplied (a switch splits the accrued interest on the capitals after the move,
;      and prices `capitalMoved + accruedMoved`), the library's bound is on the sum: the capital,
;      accrued interest and expected recovery of the pool together are below 2**128, so the
;      product is again one of two amounts.
(echo "expect unsat: a sum of three amounts is below 2**256")
(push) (assert (not (< (+ a b c) W256))) (check-sat) (pop)

; ---- splitRecovery: the surplus is split on a capital the call has just restored:
;      splitInterest(surplus, capital + restored, ...), with restored + surplus <= recovered < 2**128
(declare-const restored Int) (declare-const surplus Int)
(assert (and (>= restored 0) (>= surplus 0) (< (+ restored surplus) W128)))
(echo "expect unsat: step, (capital + restored) * surplus <= (2**128 + restored) * surplus")
(push) (assert (not (<= (* (+ a restored) surplus) (* (+ W128 restored) surplus)))) (check-sat) (pop)
(assert (<= (* (+ a restored) surplus) (* (+ W128 restored) surplus)))
(echo "expect unsat: step, (2**128 + restored) * surplus <= (2**128 + restored) * (2**128 - restored)")
(push) (assert (not (<= (* (+ W128 restored) surplus) (* (+ W128 restored) (- W128 restored))))) (check-sat) (pop)
(assert (<= (* (+ W128 restored) surplus) (* (+ W128 restored) (- W128 restored))))
(echo "expect unsat: step, (2**128 + restored) * (2**128 - restored) <= 2**256")
(push) (assert (not (<= (* (+ W128 restored) (- W128 restored)) W256))) (check-sat) (pop)
(assert (<= (* (+ W128 restored) (- W128 restored)) W256))
(echo "expect unsat: the product of the surplus split is below 2**256")
(push) (assert (not (< (* (+ a restored) surplus) W256))) (check-sat) (pop)
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
