# 'actuarial objects' that combine multiple forms of decrements (lapse, interest, death, etc)
abstract type Life end
include("binding.jl")

"""
    SingleLife(table; issue_age, issue_year=nothing, years=nothing, select=true,
               allow_open_band=false, alive=true, fractional_assump=UniformDeaths())
    SingleLife(basis::MortalityBasis; issue_year=basis.issue_year, alive=true,
               fractional_assump=UniformDeaths())
    SingleLife(mortality; issue_age, alive=true, fractional_assump=UniformDeaths())
    SingleLife(; mortality, issue_age, alive=true, fractional_assump=UniformDeaths())

A `Life` object containing the necessary assumptions for contingent maths related to a single life. Use with a `LifeContingency` to do many actuarial present value calculations.

`mortality` is one of:
- a mortality table with an explicit issue age. For a cohort the issue year defaults to the year the cohort reaches that age. This validates and stores a mortality path for the life.
- a [`MortalityBasis`](@ref). The life shares the basis, including its selected rates and table information. The issue year defaults to the year used to construct the basis and must match for cohort or calendar-year mortality.
- a vector of rates indexed by attained age, such as `table.ultimate` or `table.select[30]`. `issue_age` defaults to the vector's first age.
- a select table's vector of rate vectors, such as `table.select`. `issue_age` picks the row, and defaults to the first issue age.
- a parametric model from MortalityTables, such as `MortalityTables.Gompertz(a=0.0002, b=0.13)`. `issue_age` is required.

Keyword arguments:
- `issue_age` is the assumed issue age for the `SingleLife` and is the basis of many contingency calculations.
- `alive` (default `true`) is the life's status at issue. A life that is not alive has `survival(life, t) == 0` for every `t`; `survival(life, from, to)` is still the mortality assumption's survival for a life alive at `from`. Useful for joint lives with different statuses.
- `fractional_assump`. Default value is `UniformDeaths()`. This is a `DeathDistribution` from the `MortalityTables.jl` package and is the assumption to use for non-integer ages/times.

For table inputs, `life.basis` is the shared selection. The properties
`life.mortality`, `life.info` and `life.issue_age` read from it. For a raw vector or
parametric law, `life.basis` and `life.info` are `nothing`.

# Examples

```jldoctest
julia> vbt = MortalityTables.table("2001 VBT Residual Standard Select and Ultimate - Male Nonsmoker, ANB");

julia> SingleLife(vbt.select[30]).issue_age        # select rates for issue age 30
30

julia> SingleLife(vbt.select, issue_age=30).mortality == vbt.select[30]   # the same, picking the row by issue age
true

julia> survival(SingleLife(mortality=vbt.ultimate, issue_age=30), 10)
0.9894404665434904

julia> survival(SingleLife(MortalityTables.Gompertz(a=0.0002, b=0.13), issue_age=40), 10)
0.4750123629834455
```
"""
struct SingleLife{B,D} <: Life
    basis::B
    alive::Bool
    fractional_assump::D
    issue_year::Union{Nothing,Int}

    function SingleLife(
            basis::B; issue_year = basis isa MortalityBasis ? basis.issue_year : nothing,
            alive = true, fractional_assump::D = mt.UniformDeaths()
        ) where {B<:Union{MortalityBasis, DirectMortality}, D}
        return new{B, D}(basis, alive, fractional_assump, _issue_year(basis, issue_year))
    end
end

@inline function Base.getproperty(l::SingleLife, name::Symbol)
    basis = getfield(l, :basis)
    name === :mortality && return basis.mortality
    name === :issue_age && return basis.issue_age
    name === :info && return basis isa MortalityBasis ? basis.info : nothing
    name === :basis && return basis isa MortalityBasis ? basis : nothing
    return getfield(l, name)
end
Base.propertynames(::SingleLife, private::Bool = false) =
    (:basis, :mortality, :issue_age, :alive, :fractional_assump, :info, :issue_year)

SingleLife(m, age, alive, dist) = SingleLife(m; issue_age = age, alive, fractional_assump = dist)

SingleLife(; mortality, kwargs...) = SingleLife(mortality; kwargs...)

function SingleLife(v::AbstractVector; issue_age = firstindex(v), issue_year = nothing, alive = true, fractional_assump = mt.UniformDeaths())
    issue_age isa Integer && checkbounds(Bool, v, issue_age) ||
        throw(ArgumentError("issue_age $issue_age is outside $(axes(v, 1))"))
    if !(eltype(v) <: Real)
        any(x -> x isa AbstractVector, v) && begin
            all(x -> ismissing(x) || x isa AbstractVector, v) || throw(ArgumentError("mixed nesting"))
            ismissing(v[issue_age]) && throw(ArgumentError("missing row at $issue_age"))
            return SingleLife(v[issue_age]; issue_age, issue_year, alive, fractional_assump)
        end
        all(ismissing, v) && throw(ArgumentError("all rates are missing"))
    end
    return SingleLife(DirectMortality(copy(v), Int(issue_age)); alive, fractional_assump, issue_year)
end
function SingleLife(mortality::mt.ParametricMortality; issue_age, issue_year = nothing, alive = true, fractional_assump = mt.UniformDeaths())
    issue_age isa Integer && issue_age >= 0 || throw(ArgumentError("invalid issue_age $issue_age"))
    return SingleLife(DirectMortality(mortality, Int(issue_age)); alive, fractional_assump, issue_year)
end

function SingleLife(
        t::mt.MortalityTable; issue_age = nothing, issue_year = nothing, years = nothing,
        select = true, allow_open_band = false, alive = true, fractional_assump = mt.UniformDeaths()
    )
    basis = MortalityBasis(t; issue_age, issue_year, years, select, allow_open_band)
    return SingleLife(basis; alive, fractional_assump)
end
SingleLife(t::mt.ActuarialTable; kwargs...) =
    throw(ArgumentError("expected annual mortality, got $(mt.tableinfo(t).event). See Experimental.MultipleDecrement."))

"""
    JointAssumption()

An abstract type representing the different assumed relationship between the survival of the lives on a JointLife. Available options to use include:
- `Frasier()`
"""
abstract type JointAssumption end

"""
    Independent()

The assumption of independent lives in a joint life calculation.
Is a subtype of `JointAssumption`.
"""
struct Independent <: JointAssumption end

"""Compatibility alias for [`Independent`](@ref), the assumption of independent lives."""
const Frasier = Independent

"""
    Contingency()

An abstract type representing the different triggers for contingent benefits. Available options to use include:
- `LastSurvivor()`
- `FirstToDie()`
"""
abstract type Contingency end

"""
    LastSurvivor()
The contingency whereupon benefits are payable upon both lives passing.
Is a subtype of `Contingency`
"""
struct LastSurvivor <: Contingency end

"""
    FirstToDie()
The contingency whereupon benefits are payable upon the first life passing.
Is a subtype of `Contingency`
"""
struct FirstToDie <: Contingency end

"""
    JointLife(; lives, contingency, joint_assumption=Independent())

A `Life` object containing the necessary assumptions for contingent maths related to a joint life insurance. Use with a `LifeContingency` to do many actuarial present value calculations.

Keyword arguments:
- `lives` is a tuple of two `SingleLife`s
- `contingency` is required. It is the trigger for contingent benefits: `LastSurvivor()` or `FirstToDie()`. See `?Contingency`.
- `joint_assumption` Default value is `Independent()`, independent lives, the only assumption implemented. See `?JointAssumption`.

# Examples

```jldoctest
julia> vbt = MortalityTables.table("2001 VBT Residual Standard Select and Ultimate - Male Nonsmoker, ANB");

julia> lives = (SingleLife(vbt.select[30]), SingleLife(vbt.select[35]));

julia> round(survival(JointLife(lives=lives, contingency=LastSurvivor()), 40); digits=6)  # at least one alive
0.935943

julia> round(survival(JointLife(lives=lives, contingency=FirstToDie()), 40); digits=6)    # both alive
0.546805
```
"""
struct JointLife{L<:Tuple{SingleLife,SingleLife},C<:Contingency,J<:JointAssumption} <: Life
    lives::L
    contingency::C
    joint_assumption::J
    function JointLife(lives::L, contingency::C, assumption::J) where {L<:Tuple{SingleLife,SingleLife}, C<:Contingency, J<:JointAssumption}
        a,b = lives
        compatible(a.issue_year,b.issue_year) || throw(ArgumentError("different issue years"))
        compatible(age_basis(a),age_basis(b)) || throw(ArgumentError("different age bases"))
        new{L,C,J}(lives,contingency,assumption)
    end
end
compatible(a,b) = isnothing(a) || isnothing(b) || a==b
age_basis(l::SingleLife) = isnothing(l.info) ? nothing : l.info.age_basis

function JointLife(; lives, contingency=nothing, joint_assumption=Independent())
    isnothing(contingency) && throw(ArgumentError("specify contingency=FirstToDie() or contingency=LastSurvivor()"))
    return JointLife(lives, contingency, joint_assumption)
end

JointLife(l1::SingleLife, l2::SingleLife; kwargs...) = JointLife(; lives=(l1, l2), kwargs...)

# A rate vector's last rate covers the year from its last age, while a parametric law ends at
# its own `omega`, the last age at which it is defined.
end_age(q::AbstractVector) = lastindex(q) + 1
end_age(law::mt.ParametricMortality) = mt.omega(law)
mt.omega(l::SingleLife) = end_age(l.mortality) - l.issue_age

mt.omega(l::JointLife) = horizon(l.contingency, map(omega, l.lives))

# A joint status lasts as long as its contingency can still be active.
horizon(::LastSurvivor, omegas) = maximum(omegas)
horizon(::FirstToDie, omegas) = minimum(omegas)

"""
    survival(life::SingleLife, to_time)
    survival(life::SingleLife, from_time, to_time)

Times are durations in years from issue. With one time, use the observed status at issue:
`alive=false` gives zero, while `alive=true` uses the mortality assumption from issue.

With two times, ask the hypothetical question of surviving to `to_time` if alive at
`from_time`. This uses the mortality assumption alone, regardless of the recorded `alive`
flag. A positive result for an initially dead life does not change its status or imply
that it can become alive. Use the one-time form or product valuation when the observed
starting status should determine the result.
"""
mt.survival(l::SingleLife, to_time) = l.alive ? survival(l, 0, to_time) : zero(survival(l, 0, 0))

# Past the last rate, survival is known only once a rate of one has established extinction.
function mt.survival(l::SingleLife, from_time, to_time)
    from_age, to_age = l.issue_age + from_time, l.issue_age + to_time
    l.mortality isa AbstractVector && to_age > end_age(l.mortality) && return survival_past_table(l, from_age, to_age)
    return survival(l.mortality, from_age, to_age, l.fractional_assump)
end

# kept out of line so that the common case above stays small enough to inline
@noinline function survival_past_table(l::SingleLife, from_age, to_age)
    certain = survival(l.mortality, l.issue_age, l.issue_age, l.fractional_assump)
    from_age == to_age && return certain
    extinct(l, omega(l), from_age - l.issue_age, :alive) || throw(DomainError(to_age,
        "the mortality rates end at age $(lastindex(l.mortality)) and none from age $from_age on is 1, so survival to age $to_age is unknown; supply rates that cover it"))
    return zero(certain)
end

# Whether the assumption establishes that a contingency in `state` at `from` has ended by `t`.
# For rates that takes a rate of one: a survival probability can also round to zero.
function extinct(l::SingleLife, t, from = 0, state = starting_state(l))
    state === :dead && return true
    from < t || return false
    l.mortality isa AbstractVector || return iszero(survival(l, from, t))
    first_age = floor(Int, l.issue_age + from)
    last_age = min(floor(Int, l.issue_age + t) - 1, lastindex(l.mortality))
    # from the end, where a complete table has its rate of one
    return any(age -> coalesce(isone(l.mortality[age]), false), last_age:-1:first_age)
end
extinct(l::JointLife, t, from = 0, state = starting_state(l)) =
    !active(l, map((life, status) -> extinct(life, t, from, status) ? :dead : :alive, l.lives, state))

# Each life's status at issue.
starting_state(l::SingleLife) = l.alive ? :alive : :dead
starting_state(l::JointLife) = map(starting_state, l.lives)

"""
    survival(life)

A vector of the probabilities of being in force at each whole year from issue through
`omega(life)`. Its first element is for the date of issue, so `survival(life)[t + 1]` equals
`survival(life, t)`. A mortality law without a last age raises a `DomainError`.
"""
function mt.survival(l::L) where {L<:Life}
    ω = omega(l)
    isfinite(ω) || throw(DomainError(ω, "supply explicit finite dates, for example survival.(life, 0:20), for an unbounded mortality law"))
    return [survival(l, t) for t in 0:ω]
end

"""
    survival(life::JointLife, to_time)
    survival(life::JointLife, from_time, to_time)

With one time, the probability that `life`'s contingency is still active at `to_time`, given
each life's status at issue. With two, that probability conditional on the contingency being
active at `from_time`. This conditions on the joint status alone, not on which lives are
alive. Throws a `DomainError` when the contingency cannot be active at `from_time`.
"""
mt.survival(l::JointLife, to_time) = sum(p for (status, p) in statuses(l, to_time) if active(l, status))

function mt.survival(l::JointLife, from_time, to_time)
    from_time, to_time = promote(from_time, to_time)   # so that both accumulate in one number type
    active_then = survival(l, from_time)
    iszero(active_then) &&
        throw(DomainError(from_time, "the contingency cannot be active at time $from_time, so survival conditional on it is undefined"))
    return survival(l, to_time) / active_then
end

# The probability of each pair of statuses, given each life's probabilities of being alive and
# dead. Independent lives multiply, so this is the only place that states the joint law.
function joint_statuses(::Independent, a, b)
    T = promote_type(eltype(a), eltype(b))
    (p1, q1), (p2, q2) = widened(T, a), widened(T, b)
    return (
        (:alive, :alive) => p1 * p2,
        (:alive, :dead) => p1 * q2,
        (:dead, :alive) => q1 * p2,
        (:dead, :dead) => q1 * q2,
    )
end
# A pair that sums to one in its own number type need not do so in a wider one, so there the
# larger probability is the complement of the smaller.
widened(::Type{T}, pair::NTuple{2,T}) where {T} = pair
widened(::Type{T}, (p, q)) where {T} = p <= q ? (T(p), 1 - T(p)) : (1 - T(q), T(q))
joint_statuses(assumption::JointAssumption, a, b) = unsupported(assumption)

# The probability of each status at `t`, given the statuses at issue.
statuses(l::JointLife, t) = joint_statuses(l.joint_assumption, map(life -> alive_dead(life, t), l.lives)...)
alive_dead(l::SingleLife, t) = l.alive ? life_pair(l, 0, t) : (zero(survival(l, 0, 0)), one(survival(l, 0, 0)))

unsupported(assumption) =
    throw(ArgumentError("$(nameof(typeof(assumption))) is not implemented; the supported joint assumption is Frasier(), for independent lives"))

# Whether the contingency is still active, given each life's status.
active(::LastSurvivor, statuses) = any(==(:alive), statuses)
active(::FirstToDie, statuses) = all(==(:alive), statuses)

# Whether a life is still in force in an engine state.
active(::SingleLife, state) = state === :alive
active(l::JointLife, state) = active(l.contingency, state)

## Lives as models for the experimental engine. A single life is `:alive` or `:dead`; a
## joint life's state is the pair of its lives' statuses.

# The status at issue as a distribution for `Experimental.project`.
initial_distribution(l::SingleLife) = [starting_state(l) => one(survival(l, 0, 0))]
initial_distribution(l::JointLife) = [starting_state(l) => prod(life -> one(survival(life, 0, 0)), l.lives)]

Experimental.states(::SingleLife) = (:alive, :dead)
Experimental.states(::JointLife) = ((:alive, :alive), (:alive, :dead), (:dead, :alive), (:dead, :dead))

# The dead stay dead without consulting the mortality rates, so being dead is valid past
# the end of any table.
@inline function Experimental.transitions(l::SingleLife, interval::Experimental.Interval, state::Symbol)
    if state === :dead
        certain = survival(l, interval.start, interval.start)
        return (:alive => zero(certain), :dead => certain)
    end
    state === :alive || throw(ArgumentError("a single life's state is :alive or :dead; got $state"))
    p,q = life_pair(l, interval.start, interval.stop)
    return (:alive => p, :dead => q)
end

function Experimental.transitions(l::JointLife, interval::Experimental.Interval, state::Tuple{Symbol,Symbol})
    rows = map((life, status) -> map(last, Experimental.transitions(life, interval, status)), l.lives, state)
    return joint_statuses(l.joint_assumption, rows...)
end

@inline function life_pair(l::SingleLife, a, b)
    if l.mortality isa AbstractVector && b>omega(l)
        p = survival(l,a,b)
        return p,one(p)-p
    end
    mt.survival_decrement(l.mortality,l.issue_age+a,l.issue_age+b,l.fractional_assump)
end
mt.decrement(l::SingleLife,a,b) = a>b ? -mt.decrement(l,b,a)/survival(l,b,a) : last(life_pair(l,a,b))
mt.decrement(l::SingleLife,b) = l.alive ? mt.decrement(l,0,b) : one(survival(l,0,0))

mt.decrement(l::JointLife, t) = sum(p for (status, p) in statuses(l, t) if !active(l, status))
function mt.decrement(l::JointLife, a, b)
    a > b && return -mt.decrement(l, b, a) / survival(l, b, a)
    in_force = survival(l, a)
    iszero(in_force) && throw(DomainError(a, "impossible active contingency"))
    return death_mass(l, a, b) / in_force
end

# The probability from issue that the contingency ends between `a` and `b`. Summing the exits
# keeps them when the survival probabilities round to one.
death_mass(l::SingleLife, a, b) = (p = survival(l, a); iszero(p) ? p : p * mt.decrement(l, a, b))
function death_mass(l::JointLife, a, b)
    exits(status) = sum(q for (next, q) in Experimental.transitions(l, Experimental.Interval(promote(a, b)...), status) if !active(l, next))
    return sum(iszero(p) || !active(l, status) ? zero(p) : p * exits(status) for (status, p) in statuses(l, a))
end
