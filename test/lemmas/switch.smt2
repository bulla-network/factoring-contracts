; WTF-17, WTF-18: a switch of tranche. `burned` shares of a source tranche with `supply`
; shares and capital `capital` move `moved = realizedValue(burned, supply, capital)`. On the
; destination side a switch is a deposit of `moved + accruedMoved` at the deposit price, so
; prices.smt2 covers it: the destination's deposit price does not fall, and the shares minted
; are worth at most the value moved.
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
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
