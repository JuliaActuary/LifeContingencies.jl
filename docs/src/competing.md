# Annual competing decrements

Use the experimental model to bind assumptions once at issue. It accepts annual absolute death probabilities and an optional annual absolute lapse series. An unknown probability basis requires a choice for that event. A dependent or unresolved input cannot be combined. An open band requires explicit consent, for example `open_bands=(:lapse,)`.

```@example annual
import MortalityTables as MT
import LifeContingencies.Experimental as E
m = E.MultipleDecrement(
    (death=MT.table(1118), lapse=MT.table(1701)), E.EndOfPeriod(:lapse);
    issue_age=40, years=10, assume=(lapse=E.AssumeAbsolute(),))
claim = E.TransitionPayment((i, from, to) ->
    from === :active && to === :dead ? 100000.0 : 0.0)
contract = (; claim)
initial = [:active => 1.0]
pv = E.present_values(contract, m, .03; grid=0:10, initial)
@assert pv.claim ≈ 615.6944550237265
tail = E.present_values(contract, m, .03; grid=5:10, initial)
@assert tail.claim ≈ 767.1532537219721
pv
```

The example tests arithmetic. The user must justify combining studies and assuming an absolute basis. For a company assumption use `MT.DecrementTable([.12,.10,.08]; event=:lapse, basis=MT.ProbabilityBasis.Absolute)` and a horizon of three years or less.

If death acts first with probability .10 and lapse follows at .20, death gets .10 and lapse gets .18. Reversing the order gives .08 and .20. Both leave .72 active. The insured transition determines the claim. `E.ConstantForces()` lets both act through the year. An event with a rate of 1 then takes every exit in that year. In the last year of a table that means no lapses. If you give a lapse rate of 1 for the end of a level term, it also means no death claims in that year, so use `E.EndOfPeriod(:lapse)` if those policies lapse at the anniversary.

If you've already selected the death rates for the policy's other products, pass that `MortalityBasis` in place of the table. It brings the issue age and issue year with it.

```@example annual
using LifeContingencies: MortalityBasis
basis = MortalityBasis(MT.table(1118); issue_age=40)
shared = E.MultipleDecrement(
    (death=basis, lapse=MT.table(1701)), E.EndOfPeriod(:lapse);
    years=10, assume=(lapse=E.AssumeAbsolute(),))
@assert E.present_values(contract, shared, .03; grid=0:10, initial) == pv # hide
E.present_values(contract, shared, .03; grid=0:10, initial)
```

The grid must advance one policy year at a time. Keep the same model and curve origin when valuing at year five. `E.project` records cash flows and `E.policy_values` supplies values by state. Custom transition payments default to the observation date. On a model supporting fractional steps, `E.TransitionPayment(f; settle=ceil)` pays at the policy anniversary. An incurred payment belongs to the step containing the transition. A later conditional calculation needs explicit state for any pending claim.
