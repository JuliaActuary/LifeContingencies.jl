import MortalityTables as MT
using ..LifeContingencies: MortalityBasis, _default_issue_year, _issue_year

"""
    AssumeAbsolute()

Your statement that rates with an unknown probability basis describe the event acting alone.
[`MultipleDecrement`](@ref) requires one for each such event, for example
`assume=(lapse=AssumeAbsolute(),)`.
"""
struct AssumeAbsolute end

"""
    EndOfPeriod(event)

A rule for [`MultipleDecrement`](@ref) in which `event` happens at the end of each policy year,
to the lives that the other event has left. With `EndOfPeriod(:lapse)`, a death rate of 0.10
and a lapse rate of 0.20 give 0.10 deaths and 0.18 lapses.
"""
struct EndOfPeriod
    event::Symbol
end

"""
    ConstantForces()

A rule for [`MultipleDecrement`](@ref) in which death and lapse act together through the policy
year, each with a constant force. The exits are shared in proportion to the two forces.

A rate of 1 has an infinite force, so its event takes every exit in that year. The last death
rate in a table therefore leaves no lapses, and a lapse rate of 1 leaves no deaths. If everyone
lapses at the anniversary instead, use [`EndOfPeriod`](@ref)`(:lapse)`, which keeps the year's
deaths. Two rates of 1 in the same year raise a `DomainError`, because their shares are undefined.
"""
struct ConstantForces end

# Only rows on the same ordered event set compose.
struct Row{K, N, T}
    stay::T
    exits::NamedTuple{K, NTuple{N, T}}
end
compose(a::Row{K}, b::Row{K}) where {K} =
    Row(a.stay * b.stay, map((x, y) -> x + a.stay * y, a.exits, b.exits))

function stage(q::NamedTuple, event)
    p = q[event]
    exits = NamedTuple{keys(q)}(map(k -> k === event ? p : zero(p), keys(q)))
    return Row(one(p) - p, exits)
end
function combine(q, rule::EndOfPeriod)
    rule.event in keys(q) || throw(ArgumentError("unknown anniversary event $(rule.event)"))
    length(q) == 1 && return stage(q, only(keys(q)))
    first_event = only(filter(!=(rule.event), keys(q)))
    return compose(stage(q, first_event), stage(q, rule.event))
end
function combine(q, ::ConstantForces)
    # the limit as a rate approaches 1 and its force grows without bound
    certain = filter(k -> isone(q[k]), keys(q))
    length(certain) > 1 &&
        throw(DomainError(q, "two rates of 1 have infinite forces, so the shares of the exits are undefined; use EndOfPeriod to order the events"))
    isempty(certain) || return stage(q, only(certain))
    h = map(p -> -log1p(-p), q)
    total = sum(values(h))
    iszero(total) && return Row(one(total), h)
    return Row(exp(-total), map(x -> x / total * (-expm1(-total)), h))
end

"""
    MultipleDecrement((; death, lapse), rule; issue_age, years, issue_year=nothing,
                      assume=(;), open_bands=())
    MultipleDecrement((; death=basis, lapse), rule; years, ...)

An annual model of a policy that ends by death or lapse, for [`project`](@ref),
[`present_values`](@ref) and [`policy_values`](@ref). Its states are `:active`, `:dead` and
`:lapsed`. Leave `lapse` out for death alone.

`death` is a mortality table or a [`MortalityBasis`](@ref LifeContingencies.MortalityBasis),
which supplies the issue age and issue year. `lapse` is a `MortalityTables.DecrementTable`.
Both must hold annual absolute probabilities, meaning that each event acts alone. If a table
does not record this, state it with [`AssumeAbsolute`](@ref).

`rule` says how the two events share a year: [`EndOfPeriod`](@ref) or [`ConstantForces`](@ref).
The model covers `years` policy years from issue. Name an event in `open_bands` to use the
open-ended band of its table, for example `open_bands=(:lapse,)`.
"""
struct MultipleDecrement{R, I, C}
    rows::Vector{R}
    info::I
    choices::C
end
function MultipleDecrement(
        inputs::NamedTuple, rule::Union{EndOfPeriod, ConstantForces};
        years, issue_age = nothing, issue_year = nothing, assume = (;), open_bands = ()
    )
    haskey(inputs, :death) && all(k -> k in (:death, :lapse), keys(inputs)) ||
        throw(ArgumentError("expected death and optional lapse"))
    all(in(keys(inputs)), (keys(assume)..., open_bands...)) || throw(ArgumentError("unknown assumption or band"))
    inputs = haskey(inputs, :lapse) ? (death = inputs.death, lapse = inputs.lapse) : inputs
    info = map(_info, inputs)
    bases = unique(filter(!isnothing, map(i -> i.age_basis, values(info))))
    length(bases) <= 1 || throw(ArgumentError("incompatible age bases"))
    issue_age, issue_year = _issue(inputs.death, issue_age, issue_year)
    rates = map(keys(inputs)) do k
        t, i = inputs[k], info[k]
        t isa Union{MT.MortalityTable, MT.DecrementTable, MortalityBasis} && i.event == k ||
            throw(ArgumentError("expected $k probabilities, found $(i.event)"))
        if i.basis == MT.ProbabilityBasis.Unknown
            get(assume, k, nothing) isa AssumeAbsolute || throw(ArgumentError("declare AssumeAbsolute() for $k"))
        elseif i.basis != MT.ProbabilityBasis.Absolute || haskey(assume, k)
            throw(ArgumentError("expected absolute $k with no overriding assumption"))
        end
        _annual_rates(t; issue_age, issue_year, years, allow_open_band = k in open_bands)
    end
    rows = map(issue_age:(issue_age + years - 1)) do a
        q = NamedTuple{keys(inputs)}(promote(map(r -> float(r[a]), rates)...))
        combine(q, rule)
    end
    return MultipleDecrement(rows, info, (; issue_age, issue_year, years, assume, open_bands, rule))
end
_info(t) = MT.tableinfo(t)
_info(basis::MortalityBasis) = basis.info

# The issue age and year of the policy. A cohort or a basis fixes them.
function _issue(death, age, year)
    isnothing(age) && throw(ArgumentError("supply issue_age"))
    return age, _default_issue_year(_info(death), age, year)
end
function _issue(basis::MortalityBasis, age, year)
    isnothing(age) || age == basis.issue_age ||
        throw(ArgumentError("issue_age must match the mortality basis age $(basis.issue_age)"))
    return basis.issue_age, _issue_year(basis, isnothing(year) ? basis.issue_year : year)
end

_annual_rates(t; kwargs...) = MT.rates(t; kwargs...)
# checked when the basis was made, so only the horizon is new
function _annual_rates(basis::MortalityBasis; years, kwargs...)
    years isa Integer && years > 0 || throw(ArgumentError("need a positive horizon"))
    covered = length(basis.mortality)
    years <= covered || throw(ArgumentError("the mortality basis covers $covered policy years, not $years"))
    return basis.mortality
end

function Base.show(io::IO, m::MultipleDecrement)
    c = m.choices
    print(io, "MultipleDecrement(issue_age=", c.issue_age)
    isnothing(c.issue_year) || print(io, ", issue_year=", c.issue_year)
    print(io, ", years=", c.years, ", rule=", c.rule)
    foreach((k, i) -> isnothing(i.source) || print(io, ", ", k, " from ", i.source), keys(m.info), values(m.info))
    return print(io, ")")
end

states(m::MultipleDecrement) = haskey(m.info, :lapse) ? (:active, :dead, :lapsed) : (:active, :dead)
function transitions(m::MultipleDecrement, i::Interval, s)
    isinteger(i.start) && i.stop == i.start + 1 && 0 <= i.start < length(m.rows) ||
        throw(ArgumentError("expected a covered annual policy interval"))
    s in states(m) || throw(ArgumentError("unknown state $s"))
    r = m.rows[Int(i.stop)]
    s === :active || return (s => one(r.stay),)
    if haskey(r.exits, :lapse)
        return (:active => r.stay, :dead => r.exits.death, :lapsed => r.exits.lapse)
    end
    return (:active => r.stay, :dead => r.exits.death)
end

function check_grid(m::MultipleDecrement, grid)
    check_grid(grid)
    0 <= first(grid) <= last(grid) <= length(m.rows) && isinteger(first(grid)) &&
        all(i -> grid[i + 1] == grid[i] + 1, firstindex(grid):(lastindex(grid) - 1)) ||
        throw(ArgumentError("expected covered annual policy dates"))
    return nothing
end
