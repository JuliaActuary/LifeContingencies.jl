"""
    PricedPolicy(benefit, premiums; premium=nothing)

An immutable priced policy holding a benefit product, a premium annuity and its established
annualized premium. Products must share their issue mortality and interest basis. Omit
`premium` to price by equivalence once, or supply a finite premium for an existing policy.
Revaluation via [`policy_value`](@ref) retains this premium and contractual timing.
At frequency `f`, each premium installment is `premium/f`.
"""
struct PricedPolicy{B,A,T}
    benefit::B
    premiums::A
    premium::T
    function PricedPolicy(benefit::Insurance, premiums::Annuity; premium=nothing)
        check_common_basis(benefit, premiums)
        p = isnothing(premium) ? premium_net(benefit, premiums) : premium
        p isa Real && isfinite(p) || throw(ArgumentError("premium must be a finite real amount; got $p"))
        return new{typeof(benefit),typeof(premiums),typeof(p)}(benefit, premiums, p)
    end
end
Base.broadcastable(p::PricedPolicy) = Ref(p)

same_life(a::SingleLife, b::SingleLife) =
    same_origin(a, b) && a.issue_year == b.issue_year && isequal(a.mortality, b.mortality) && isequal(a.fractional_assump, b.fractional_assump)
same_life(a::JointLife, b::JointLife) =
    same_origin(a, b) && isequal(a.joint_assumption, b.joint_assumption) && all(same_life.(a.lives, b.lives))
same_life(a::Life, b::Life) = false
same_origin(a::SingleLife, b::SingleLife) = a.issue_age == b.issue_age && a.alive == b.alive
same_origin(a::JointLife, b::JointLife) =
    isequal(a.contingency, b.contingency) && all(same_origin.(a.lives, b.lives))
same_origin(a::Life, b::Life) = false

# The recorded issue year, or `nothing`. Joint lives share one, whichever life records it.
issue_year(l::SingleLife) = l.issue_year
function issue_year(l::JointLife)
    a, b = map(issue_year, l.lives)
    return isnothing(a) ? b : a
end

function check_common_basis(b, p)
    p.certain == 0 || throw(ArgumentError("premium annuities cannot guarantee premiums after death; use certain=0"))
    same_life(b.life, p.life) && isequal(b.int, p.int) ||
        throw(ArgumentError("benefits and premiums must share an issue mortality and interest basis"))
end

"""
    premium_net(benefit, premiums)

Price the benefit by equivalence against an annualized premium annuity on their common
basis. A zero premium-annuity PV is undefined. Access `policy.premium` for an established
premium, which may differ from this equivalence premium.
"""
function premium_net(benefit::Insurance, premiums::Annuity)
    check_common_basis(benefit, premiums)
    return equivalence_premium(present_value(benefit), present_value(premiums))
end
premium_net(life::Life, interest, args...) = premium_net(LifeContingency(life, interest), args...)

scale_component(c::StatePayment, a) = StatePayment((t, s) -> a * c.f(t, s))
scale_component(c::TransitionPayment, a) = TransitionPayment((i, s, d) -> a * c.f(i, s, d),c.settle)
scale_component(c::CertainPayment, a) = CertainPayment(c.times, a .* c.amounts)

# Keep certain installments outside the state recursion. A suffix sweep values them in
# linear discount work, without rescanning every guarantee at every state and date.
function certain_tails!(result, component, curve, times, include_now)
    c = component
    isempty(c.times) && return result
    order = sortperm(collect(times); rev=true)
    k = length(c.times)
    tail = zero(eltype(result))
    anchor = nothing
    for i in order
        t = times[i]
        while k >= 1 && (c.times[k] > t || (include_now && c.times[k] == t))
            date = c.times[k]
            isnothing(anchor) || iszero(tail) || (tail *= discount(curve, date, anchor))
            tail += c.amounts[k]
            anchor = date
            k -= 1
        end
        # Interval factors avoid underflow/cancellation in ratios of issue-date PVs.
        iszero(tail) || (result[i] += tail * discount(curve, t, anchor))
    end
end

function prepare_product(product, coefficient, life)
    (; contract, grid) = unit_payments(product, life)
    scaled = map(c->scale_component(c,coefficient),contract)
    return (; contract=scaled, grid, due=is_due(product))
end

outstanding_dates(product::DeathBenefit, life, state) = 1:benefit_years(product.term, life)
outstanding_dates(product::Endowment, life, state) = 1:product.term
function outstanding_dates(product::Annuity, life, state)
    s = schedule(product, life)
    # A contingent installment at the date by which everyone has died is owed only to a life
    # observed alive then.
    unclaimed = isnothing(state) && s.guaranteed < length(s.times) && last(s.times) == s.horizon && extinct(life, s.horizon)
    return s.times[1:(end - unclaimed)]
end

outstanding(dates, due, t, phase) =
    !isempty(dates) && (last(dates) > t || (due && phase === :before && insorted(t, dates)))

function policy_basis(policy, basis)
    basis = isnothing(basis) ? LifeContingency(policy.benefit) : basis
    basis isa LifeContingency || throw(ArgumentError("basis must be a LifeContingency"))
    same_origin(policy.benefit.life, basis.life) ||
        throw(ArgumentError("valuation basis must retain original age origins, starting statuses, life order and contingency"))
    # a missing year is unknown rather than different: an undated table can be revalued on a cohort
    issued, valued = issue_year(policy.benefit.life), issue_year(basis.life)
    compatible(issued, valued) ||
        throw(ArgumentError("the valuation basis has issue year $valued, but the policy was issued in $issued"))
    return basis
end

function policy_value_column(policy, times; basis=nothing, state=nothing, phase=:before)
    basis = policy_basis(policy, basis)
    for t in times
        t isa Integer || throw(ArgumentError("policy values require integer anniversaries; got $t"))
        check_valuation(t, phase, basis.life, state)
        check_observation(policy.benefit, basis.life, t, state, phase)
        check_observation(policy.premiums, basis.life, t, state, phase)
    end
    check_valuation(0, phase, basis.life, state)
    T = promote_type(value_type(basis.life, basis.int), typeof(policy.premium))
    isempty(times) && return T[]
    b = prepare_product(policy.benefit, benefit(policy.benefit), basis.life)
    p = prepare_product(policy.premiums, -policy.premium * benefit(policy.premiums), basis.life)
    bdates = outstanding_dates(policy.benefit, basis.life, state)
    pdates = outstanding_dates(policy.premiums, basis.life, state)
    return fixed_policy_values(b, p, bdates, pdates, basis.life, basis.int, times,
        state, phase, Experimental.states(basis.life), T)
end

include("policy_values.jl")

"""
    policy_value(policy::PricedPolicy, time_or_times; basis=nothing, state=nothing, phase=:before)

Prospective benefit values less the policy's scheduled premiums at integer anniversaries.
A new `LifeContingency` `basis` changes valuation assumptions while retaining the stored
premium. This does not recompute a valuation net premium. The basis keeps the issue ages and
starting statuses, and the issue year if both record one. A collection returns a numeric
vector in the supplied order, using one occupancy pass and one backward pass.

By default, condition on the contingency remaining active; `state` supplies a known status.
End-period benefits have settled; `phase=:before` includes due installments and `:after`
settles them too. With only an annual premium due, these are the terminal and initial
values respectively. Settled contracts have zero value; impossible conditioning before
termination raises `DomainError`. Expenses are not modeled by these unit products.
Remaining guarantees do not make impossible active-state conditioning valid: pass a known
`state` (for example, `:dead`) to value those obligations after extinction. Joint horizons
retain both lives' mortality support even if one life was dead at issue.

A life observed alive needs rates from that date to the last payment that depends on
survival, or a rate of 1 in between. Otherwise its value is unknown and the call raises a
`DomainError`, for a collection also if this holds for only one of the times.
"""
policy_value(p::PricedPolicy, t::Integer; kwargs...) =
    only(policy_value_column(p, (t,); kwargs...))
policy_value(p::PricedPolicy, times::AbstractVector; kwargs...) =
    policy_value_column(p, Base.has_offset_axes(times) ? collect(times) : times; kwargs...)
policy_value(p::PricedPolicy, t::Real; kwargs...) = throw(ArgumentError("policy values require integer anniversaries; got $t"))

# Textbook NPR: establish the equivalence premium on the very basis being valued.
# Revaluation with a retained premium is deliberately available only via policy_value.
"""
    reserve_premium_net(lc::LifeContingency, time_or_times; state=nothing, phase=:before)
    reserve_premium_net(life, interest, time_or_times; state=nothing, phase=:before)

Textbook whole-life net premium reserves with annual premiums. Both the equivalence premium
and the future benefits are calculated on the supplied `lc` basis. Pass a nonnegative
integer anniversary or a vector/range of anniversaries; a collection returns values in
its supplied order. No alternative valuation basis or stored-premium policy is accepted.
Pass a range for a reserve column; each call establishes the equivalence premium anew.
Use [`policy_value`](@ref) with a [`PricedPolicy`](@ref) for established premiums, finite
contracts, limited-pay business or revaluation on another basis. These unit products do
not implement statutory or GAAP reserve methods.

Death benefits through the valuation anniversary have settled. `phase=:before` includes
the premium due then (terminal reserve); `phase=:after` settles it (initial reserve).
Default conditioning is on the contingency remaining active; `state` supplies a known
single or joint status. Impossible conditioning before contractual termination raises
`DomainError`. So does a life observed alive if later rates exist and none of them is 1.
On the date the rates end, the reserve for a life observed alive is minus the premium due
then. Once all obligations have settled, the reserve is zero.
"""
reserve_premium_net(lc::LifeContingency, times; state=nothing, phase=:before) =
    policy_value(PricedPolicy(Insurance(lc), AnnuityDue(lc)), times; state, phase)
reserve_premium_net(life::Life, interest, times; state=nothing, phase=:before) =
    reserve_premium_net(LifeContingency(life, interest), times; state, phase)
