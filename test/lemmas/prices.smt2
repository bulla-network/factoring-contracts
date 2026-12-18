; WTF-19, INV-7: the two prices. A deposit of `value` into a tranche with `supply` shares and
; capital `capital`. `dpn` is the numerator of its deposit price,
; depositPriceNumerator(capital, accrued, expected): the deposit price is dpn / supply, the
; realized share price capital / supply.
(declare-const value Int) (declare-const supply Int) (declare-const capital Int)
(declare-const accrued Int) (declare-const expected Int) (declare-const dpn Int)
(declare-const n Int)
(assert (and (>= value 0) (> supply 0) (>= capital 0) (>= accrued 0) (>= expected 0) (>= n 0)))
(assert (= dpn (depositPriceNumerator capital accrued expected)))
(assert (> dpn 0))
(echo "expect sat: the hypotheses can hold") (check-sat)

(echo "expect unsat: the numerator of the deposit price is at least the capital, so the deposit price is never below the realized share price")
(push) (assert (not (>= dpn capital))) (check-sat) (pop) (assert (>= dpn capital))
(echo "expect unsat: a tranche with shares and a deposit price above zero is priced")
(push) (assert (not (and (sharesForValue.priced value supply dpn) (valueForShares.priced n supply dpn)))) (check-sat) (pop)

(define-fun shares () Int (sharesForValue.shares value supply dpn))
(define-fun exit () Int (realizedValue shares (+ supply shares) (+ capital value)))

(echo "expect unsat: the shares minted are not negative")
(push) (assert (not (>= shares 0))) (check-sat) (pop) (assert (>= shares 0))
(echo "expect unsat: minting rounds down: shares * dpn <= value * supply")
(push) (assert (not (<= (* shares dpn) (* value supply)))) (check-sat) (pop)
(assert (<= (* shares dpn) (* value supply)))
(echo "expect unsat: minting loses less than one share: (shares + 1) * dpn > value * supply")
(push) (assert (not (> (* (+ shares 1) dpn) (* value supply)))) (check-sat) (pop)
(assert (> (* (+ shares 1) dpn) (* value supply)))

(echo "expect unsat: the deposit price does not fall: (dpn + value) * supply >= dpn * (supply + shares)")
(push) (assert (not (>= (* (+ dpn value) supply) (* dpn (+ supply shares))))) (check-sat) (pop)
(echo "expect unsat: step, shares * capital <= shares * dpn")
(push) (assert (not (<= (* shares capital) (* shares dpn)))) (check-sat) (pop)
(assert (<= (* shares capital) (* shares dpn)))
(echo "expect unsat: the realized price does not fall: (capital + value) * supply >= capital * (supply + shares)")
(push) (assert (not (>= (* (+ capital value) supply) (* capital (+ supply shares))))) (check-sat) (pop)

(echo "expect unsat: previewMint of the shares minted costs at most the value")
(push) (assert (not (<= (valueForShares.value shares supply dpn) value))) (check-sat) (pop)
(echo "expect unsat: previewMint of one share more costs more than the value")
(push) (assert (not (> (valueForShares.value (+ shares 1) supply dpn) value))) (check-sat) (pop)

(echo "expect unsat: previewMint rounds up: cost * supply >= n * dpn")
(push) (assert (not (>= (* (valueForShares.value n supply dpn) supply) (* n dpn)))) (check-sat) (pop)
(echo "expect unsat: previewMint costs less than one unit too much: cost * supply < n * dpn + supply")
(push) (assert (not (< (* (valueForShares.value n supply dpn) supply) (+ (* n dpn) supply)))) (check-sat) (pop)
(echo "expect unsat: paying the previewMint price mints at least the shares asked for")
(push) (assert (not (>= (sharesForValue.shares (valueForShares.value n supply dpn) supply dpn) n))) (check-sat) (pop)

(echo "expect unsat: an exit rounds down: v * supply <= n * capital")
(push) (assert (not (<= (* (realizedValue n supply capital) supply) (* n capital)))) (check-sat) (pop)
(echo "expect unsat: an exit of at most the supply pays at most the capital")
(push) (assert (not (=> (<= n supply) (<= (realizedValue n supply capital) capital)))) (check-sat) (pop)

(echo "expect unsat: step, exit * (supply + shares) <= shares * (capital + value)")
(push) (assert (not (<= (* exit (+ supply shares)) (* shares (+ capital value))))) (check-sat) (pop)
(assert (<= (* exit (+ supply shares)) (* shares (+ capital value))))
(echo "expect unsat: step, shares * (capital + value) <= value * (supply + shares)")
(push) (assert (not (<= (* shares (+ capital value)) (* value (+ supply shares))))) (check-sat) (pop)
(assert (<= (* shares (+ capital value)) (* value (+ supply shares))))
(echo "expect unsat: a deposit redeemed at once returns at most what was put in")
(push) (assert (not (<= exit value))) (check-sat) (pop)
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
