; INV-3: the rounding bound of accruedProfits(). The invoice module keeps an exact aggregate
; X = sum_i x_i in RAY, with x_i = rate_i * elapsed_i (test/halmos/AccruedProfitsCheck.t.sol
; proves the aggregate exact), and reports floor(X / RAY). Invoice i alone has accrued
; a_i = floor(x_i / RAY). With n >= 1 active invoices:
;     sum_i a_i  <=  floor(X / RAY)  <=  sum_i a_i + (n - 1)
; Proof by induction on n. Base case, n == 1: both sides are floor(x_1 / RAY). The step is
; proved below; `sumA` is sum_i a_i for the first n invoices, `x` their aggregate and `y` the
; x of the invoice added.
(define-fun RAY () Int 1000000000000000000000000000)
(declare-const x Int) (declare-const y Int) (declare-const sumA Int) (declare-const n Int)
(assert (and (>= x 0) (>= y 0) (>= n 1)))
(echo "expect sat: the hypotheses can hold") (check-sat)

(echo "expect unsat: a floor of a sum is the sum of the floors, or one more")
(push) (assert (not (and (<= (+ (div x RAY) (div y RAY)) (div (+ x y) RAY))
                         (<= (div (+ x y) RAY) (+ (div x RAY) (div y RAY) 1))))) (check-sat) (pop)
; induction step: the bound for n invoices with aggregate x gives the bound for n + 1
(assert (and (<= sumA (div x RAY)) (<= (div x RAY) (+ sumA (- n 1)))))
(echo "expect unsat: induction step, the bound holds for n + 1 invoices")
(push) (assert (not (and (<= (+ sumA (div y RAY)) (div (+ x y) RAY))
                         (<= (div (+ x y) RAY) (+ sumA (div y RAY) (- (+ n 1) 1)))))) (check-sat) (pop)
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
