// The facts about a shift to the right that the fade rules take as known (Common.spec), proved
// here for all values.
import "Common.spec";

/// A shift to the right keeps the order of two values.
rule shiftKeepsOrder_holds(uint256 x, uint256 y, uint256 p) {
    assert shiftKeepsOrder(x, y, p);
}

/// Shifting further gives at most the half shifted by less.
rule shiftFurtherHalves_holds(uint256 x, uint256 p, uint256 q) {
    assert shiftFurtherHalves(x, p, q);
}

/// A shift by the sum of two counts of at most 128 is the division by the two powers of two.
rule shiftBySumDivides_holds(uint256 x, uint256 p, uint256 q, uint256 both) {
    assert shiftBySumDivides(x, p, q, both);
}
