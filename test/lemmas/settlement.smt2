; WTF-7, WTF-19, INV-7: shares at the realized share price. A settlement may pay out at most
; `room` of a tranche with `supply` shares and capital `capital`: it burns at most
; n = sharesForRealizedValue(room, supply, capital) shares and pays their realized value.
; `convertToShares` reports the same figure.
(declare-const room Int) (declare-const supply Int) (declare-const capital Int) (declare-const s Int)
(assert (and (>= room 0) (> supply 0) (> capital 0) (>= s 0)))
(echo "expect sat: the hypotheses can hold") (check-sat)

(define-fun n () Int (sharesForRealizedValue room supply capital))

(echo "expect unsat: the shares are not negative")
(push) (assert (not (>= n 0))) (check-sat) (pop) (assert (>= n 0))
(echo "expect unsat: step, n * capital <= room * supply")
(push) (assert (not (<= (* n capital) (* room supply)))) (check-sat) (pop)
(assert (<= (* n capital) (* room supply)))
(echo "expect unsat: the realized value of the shares is at most the room")
(push) (assert (not (<= (realizedValue n supply capital) room))) (check-sat) (pop)
(echo "expect unsat: step, s * capital <= n * capital when s <= n")
(push) (assert (not (=> (<= s n) (<= (* s capital) (* n capital))))) (check-sat) (pop)
(assert (=> (<= s n) (<= (* s capital) (* n capital))))
(echo "expect unsat: so is the realized value of any smaller number of shares")
(push) (assert (not (=> (<= s n) (<= (realizedValue s supply capital) room)))) (check-sat) (pop)
(echo "expect unsat: a room of the whole capital covers the whole supply")
(push) (assert (not (= (sharesForRealizedValue capital supply capital) supply))) (check-sat) (pop)
(echo "expect unsat: a tranche with no shares gives one share per unit, and one with shares and no capital gives none")
(push)
(assert (not (and (= (sharesForRealizedValue room 0 capital) room) (= (sharesForRealizedValue room supply 0) 0))))
(check-sat)
(pop)
(echo "expect sat: the hypotheses and the steps are consistent") (check-sat)
