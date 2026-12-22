# Design and internals

Two projections leave 72% of policies in force at year end. One values a death benefit at 10,000 and the other at 8,000. Can both be right?

Suppose the benefit is 100,000, interest is zero, and the annual probabilities of death and lapse acting separately are 10% and 20%. If death acts first, everyone is exposed to the death risk. If lapse acts first, only 80% are. The same proportion leaves, but a different proportion qualifies for payment.

| Order within the year | Active | Dead | Lapsed | Expected claim |
|:----------------------|-------:|-----:|-------:|---------------:|
| Death then lapse | 72% | 10% | 18% | 10,000 |
| Lapse then death | 72% | 8% | 20% | 8,000 |

**Mathematics** tells us how to combine the probabilities once we know the order. **Actuarial judgment** determines whether the rates can be combined and which timing assumption to use. **The contract** specifies the event that triggers payment and when the money is due. Testing only the active proportion would miss an error in any of those decisions.

## Two inputs, two directions

```@raw html
<div style="overflow-x:auto">
<svg viewBox="0 0 700 204" style="min-width:570px;width:100%;display:block" role="img" aria-labelledby="lc-title lc-desc" xmlns="http://www.w3.org/2000/svg">
<title id="lc-title">How one contract supports two calculations</title>
<desc id="lc-desc">Mortality and policy details give transition probabilities. The contract supplies payment rules. Forward projection carries probabilities to cash flows. Backward valuation discounts future values to each starting state.</desc>
<defs><marker id="lc-arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto"><path fill="currentColor" d="M0 0L10 5L0 10Z"/></marker></defs>
<g stroke="currentColor" stroke-width="1.5" fill="none" marker-end="url(#lc-arrow)">
<path d="M210 44H248"/>
<path d="M210 158H248"/>
<path d="M350 76V101H470V44H488"/>
<path d="M350 126V101H470V158H488"/>
</g>
<g text-anchor="middle" fill="currentColor" font-size="15">
<g transform="translate(110 44)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="currentColor" stroke-opacity=".65" fill="currentColor" fill-opacity=".08"/>
<text y="-4" font-weight="600">Assumptions</text><text y="17" font-size="14">rates and issue details</text>
</g>
<g transform="translate(350 44)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="#168f83" stroke-opacity=".65" fill="#168f83" fill-opacity=".08"/>
<text y="-4" font-weight="600">State model</text><text y="17" font-size="14">transition probabilities</text>
</g>
<g transform="translate(110 158)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="currentColor" stroke-opacity=".65" fill="currentColor" fill-opacity=".08"/>
<text y="-4" font-weight="600">Contract</text><text y="17" font-size="14">benefits and premiums</text>
</g>
<g transform="translate(350 158)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="#168f83" stroke-opacity=".65" fill="#168f83" fill-opacity=".08"/>
<text y="-4" font-weight="600">Payment rules</text><text y="17" font-size="14">event, amount, due date</text>
</g>
<g transform="translate(590 44)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="#5586ce" stroke-opacity=".65" fill="#5586ce" fill-opacity=".08"/>
<text y="-4" font-weight="600">Forward</text><text y="17" font-size="14">mass → cash flows</text>
</g>
<g transform="translate(590 158)">
<rect x="-100" y="-32" width="200" height="64" rx="9" stroke="#5586ce" stroke-opacity=".65" fill="#5586ce" fill-opacity=".08"/>
<text y="-4" font-weight="600">Backward</text><text y="17" font-size="14">values → reserves</text>
</g>
</g>
</svg>
</div>
```

The stable insurance and annuity constructors supply payment rules for common products. The [experimental API](experimental-api.md) exposes the model and payments separately. To see why that matters, change the order of the exits while keeping the contract fixed.

```@example design
import MortalityTables as MT
import LifeContingencies as LC
import LifeContingencies.Experimental as E

death = MT.MortalityTable(MT.UltimateMortality([0.10]; start_age=40))
lapse = MT.DecrementTable([0.20]; event=:lapse, basis=MT.ProbabilityBasis.Absolute)
model(last_event) = E.MultipleDecrement(
    (; death, lapse), E.EndOfPeriod(last_event); issue_age=40, years=1)

claim = E.TransitionPayment((i, from, to) ->
    from === :active && to === :dead ? 100_000.0 : 0.0)
contract = (; claim)
initial = [:active => 1.0]
grid = 0:1

function compare_orders(m)
    p = E.project(contract, m; grid, initial)
    v = E.present_values(contract, m, 0.0; grid, initial)
    b = E.policy_values(contract, m, 0.0; grid, terminal=0)
    @assert v.claim ≈ only(p.cashflows.claim).amount
    @assert v.claim ≈ b.before[:active].claim
    (active=p.final[:active], benefit=v.claim)
end

death_first = compare_orders(model(:lapse))
lapse_first = compare_orders(model(:death))
@assert death_first.active ≈ lapse_first.active ≈ 0.72
@assert death_first.benefit ≈ 10_000 && lapse_first.benefit ≈ 8_000
(; death_first, lapse_first)
```

Paying on every exit from `:active` would give 28,000 in both cases. The predicate names the insured transition explicitly. To add a surrender benefit, keep the model and add a second named payment on `:active` to `:lapsed`. Keeping the components separate also exposes errors that would cancel in a net value.

## What belongs to a life?

MortalityTables knows which published ages an issue-age label covers. LifeContingencies knows the policy's actual issue age, year and status. A `MortalityBasis` connects the two. It takes a checked copy of the annual path at issue and keeps the table information once. The projection loop can then use age-indexed numbers without consulting the registry again.

```@example design
vbt = MT.table(1118)
basis = LC.MortalityBasis(vbt; issue_age=40)
a = LC.SingleLife(basis; issue_year=2024)
b = LC.SingleLife(basis; issue_year=2025, fractional_assump=MT.ConstantForce())
@assert a.basis === b.basis === basis
@assert a.info === b.info === basis.info
@assert MT.survival(a, 10) ≈ MT.survival(b, 10)
(a.issue_age, a.issue_year, b.issue_year)
```

A view into the original table would let a later spreadsheet adjustment change existing policies. Copying for every policy would duplicate the same rates across a portfolio. Explicit sharing lets the caller decide which policies use the same assumption. Treat shared rates as read-only. Build a new basis for a new scenario.

Two lives can agree at every birthday and disagree between birthdays. That is why the fractional-age convention belongs to the life. A cohort also ties an age to a calendar year, so the freedom to vary issue year in this example depends on the table. See [Reusing mortality rates](@ref shared-mortality).

## How much state do we need?

For permanent exits, every row of the transition matrix except the active row is an identity row. The [annual model](competing.md) stores the active probability ``p`` and a vector ``q`` of exit probabilities keyed by event. Combining successive stages gives

```math
(p,q)\star(r,s)=(pr,\ q+p\,s).
```

An exit occurs in the first stage or after staying active through it. The operation is associative with identity ``(1,0)``. This lets us regroup stages without changing the answer. Exchanging them is a different operation, as the opening example shows. The [implementation](https://github.com/JuliaActuary/LifeContingencies.jl/blob/4315056/src/decrements.jl) requires matching event names and order so an exit cannot be paired with the wrong cause.

Taking only the stay probability preserves composition because the result is ``pr``. That simplification fails with recovery. Suppose an active life leaves with probability 0.2 each year and an inactive life returns with probability 0.5. The probability of being active in two years is ``0.8^2 + 0.2 \times 0.5 = 0.74``. Multiplying the two stay probabilities gives 0.64 and loses those who returned. Use a [multi-state model](multi-state-models.md) when the future depends on which state a life entered.

`MultipleDecrement` takes annual absolute probabilities. An unknown basis requires an explicit assumption for that event. A dependent rate already reflects competing risks in its study, so applying the competition again can double count it. `ConstantForces()` replaces the ordering assumption with simultaneous constant forces. A rate of 1 implies an infinite force, which leaves nothing for the other event. We accept that for death, because a mortality table usually ends with a rate of 1. A lapse rate of 1 raises an error, since the model would otherwise drop that year's death claims.

## Why forward and backward values agree

Let ``\pi_t`` be a row of probabilities at time ``t``, ``P_t`` the transition matrix to the next date ``u``, and ``V_u`` a column giving the continuation value for each possible state at ``u``. Moving probabilities forward and moving values backward give the same expected continuation value.

```math
(\pi_t P_t)V_u = \pi_t(P_t V_u).
```

That identity is the reason we can test two different algorithms against each other. The forward calculation answers “how many reach each state?” The backward calculation answers “what is the remaining contract worth if we start in this state?”

For a given payment component, let ``g_t`` contain the expected value at ``t`` of payments assigned to this step, by starting state. Include any benefit triggered during the step at its discounted settlement value. Let ``D(t,u)`` discount one unit from ``u`` to ``t``. Then

```math
V_t = g_t + D(t,u)P_t V_u.
```

Substitute the next step into this equation. The first two contributions are ``g_t + D(t,u)P_t g_u``, with the same “first, then conditional on reaching the second” structure as the exit formula. A consistent split assigns each payment once. A premium due at the split date belongs in the value just before payment and drops out just after.

| Calculation | What it retains | Useful check |
|:------------|:-----------------|:-------------|
| `project` | Expected payments by component and date | Check an anniversary and an amount by hand. |
| `present_values` | Discounted totals by component | Discount the projected payments at their actual dates. |
| `policy_values` | Conditional values by starting state | Weight the before-payment values by the same initial probabilities. |

Comparisons require the same starting information, cutoff and terminal conditions. An additional in-force factor on projected expected claims would apply survival twice.

## Three dates worth keeping distinct

**Observation and settlement.** A monthly premium grid can reveal a death in March even when the benefit is due at the policy anniversary in December. The transition creates the claim. The settlement rule determines the date used for discounting. A later valuation of an already incurred claim needs information about the unpaid obligation. The state “dead” alone cannot distinguish a paid claim from a pending one.

**Valuation.** At policy year five, a life selected at 40 is now 45 and entering policy year six. Selecting a new row at 45 would restart selection. The original premium in a `PricedPolicy` also survives revaluation. A new valuation basis can change the reserve without changing what the policyholder owes.

A curve with issue-date discount factors ``v(t)`` gives ``D(5,10)=v(10)/v(5)``. Using ``v(5)`` instead restarts the curve. Flat interest hides this bug. In the [ten-year policy test](https://github.com/JuliaActuary/LifeContingencies.jl/blob/4315056/test/joint_v4.jl), restarting the non-flat curve raises the conditional claim value from 697.11 to 763.48. See [Valuation and reserves](valuation-and-reserves.md) for the distinction between a future value under the original distribution and a reserve conditional on status.

## When extending the engine

1. **New assumption.** Check the event, basis, age convention and time support at binding. Refuse intervals the model cannot represent. Splitting an annual lapse into twelve applications of the annual rate would change the contract's projected experience.
2. **New state.** Keep whatever determines future transitions and payments. Compare a short model with explicit path enumeration, as in the [recovery tests](https://github.com/JuliaActuary/LifeContingencies.jl/blob/4315056/test/engine.jl).
3. **New benefit.** Choose a state payment for occupancy, a transition payment for an event or a certain payment for a fixed obligation. Test a path where it pays and one where it must stay zero.
4. **New optimization.** Preserve all three valuation checks for each payment. Where the model permits a finer grid, test that an extra observation leaves contractual payment dates intact. The [policy tests](https://github.com/JuliaActuary/LifeContingencies.jl/blob/4315056/test/policies.jl) cover monthly premiums with annual settlement and the cost of calculating a column of reserves.
