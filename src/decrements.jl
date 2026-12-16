import MortalityTables as MT

struct AssumeAbsolute end
struct EndOfPeriod
    event::Symbol
end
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
    any(isone, values(q)) && throw(DomainError(q, "a certain exit has infinite force"))
    h = map(p -> -log1p(-p), q)
    total = sum(values(h))
    iszero(total) && return Row(one(total), h)
    return Row(exp(-total), map(x -> x / total * (-expm1(-total)), h))
end

"""Bind annual absolute death and optional lapse rates to the original policy clock."""
struct MultipleDecrement{R, I, C}
    rows::Vector{R}
    info::I
    choices::C
end
function MultipleDecrement(
        inputs::NamedTuple, rule::Union{EndOfPeriod, ConstantForces};
        issue_age, years, issue_year = nothing, assume = (;), open_bands = ()
    )
    haskey(inputs, :death) && all(k -> k in (:death, :lapse), keys(inputs)) ||
        throw(ArgumentError("expected death and optional lapse"))
    all(in(keys(inputs)), (keys(assume)..., open_bands...)) || throw(ArgumentError("unknown assumption or band"))
    inputs = haskey(inputs, :lapse) ? (death = inputs.death, lapse = inputs.lapse) : inputs
    info = map(MT.tableinfo, inputs)
    bases = unique(filter(!isnothing, map(i -> i.age_basis, values(info))))
    length(bases) <= 1 || throw(ArgumentError("incompatible age bases"))
    # A death cohort fixes the calendar year for the starting age.
    if isnothing(issue_year) && info.death.time_basis == MT.TimeBasis.Cohort
        issue_year = info.death.base_year + issue_age - info.death.anchor_age
    end
    rates = map(keys(inputs)) do k
        t, i = inputs[k], info[k]
        t isa Union{MT.MortalityTable, MT.DecrementTable} && i.event == k ||
            throw(ArgumentError("expected $k probabilities, found $(i.event)"))
        if i.basis == MT.ProbabilityBasis.Unknown
            get(assume, k, nothing) isa AssumeAbsolute || throw(ArgumentError("declare AssumeAbsolute() for $k"))
        elseif i.basis != MT.ProbabilityBasis.Absolute || haskey(assume, k)
            throw(ArgumentError("expected absolute $k with no overriding assumption"))
        end
        MT.rates(t; issue_age, issue_year, years, allow_open_band = k in open_bands)
    end
    rows = map(issue_age:(issue_age + years - 1)) do a
        q = NamedTuple{keys(inputs)}(promote(map(r -> float(r[a]), rates)...))
        combine(q, rule)
    end
    return MultipleDecrement(rows, info, (; issue_age, issue_year, years, assume, open_bands, rule))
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
