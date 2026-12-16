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
    return SingleLife(copy(v), Int(issue_age), alive, fractional_assump, nothing, issue_year)
end
function SingleLife(mortality::mt.ParametricMortality; issue_age, issue_year = nothing, alive = true, fractional_assump = mt.UniformDeaths())
    issue_age isa Integer && issue_age >= 0 || throw(ArgumentError("invalid issue_age $issue_age"))
    return SingleLife(mortality, Int(issue_age), alive, fractional_assump, nothing, issue_year)
end

_calendar_bound(info::mt.TableInfo) =
    info.time_basis == mt.TimeBasis.Cohort || any(a -> a.name === :calendar_year, info.axes)

@inline function _mortality_binding_info(t, issue_age)
    issue_age isa Integer || throw(ArgumentError("supply an integer issue_age"))
    info = mt.tableinfo(t)
    info.event === :death && info.basis != mt.ProbabilityBasis.Dependent ||
        throw(ArgumentError("expected standalone mortality"))
    return info
end

"""
    MortalityBasis(table; issue_age, issue_year=nothing, years=nothing,
                   select=true, allow_open_band=false)

Validate and store a mortality path from a table for use by multiple lives. The basis
owns its rates independently of the source table. Every [`SingleLife`](@ref) built from
the basis shares the same vector, so treat the shared rates as read-only.

A cohort or a table with a calendar-year axis requires a matching `issue_year` at
construction. For an age- or duration-based period table, the issue year is optional.
`years` limits the path to the requested number of policy years. `select=false` uses
ultimate rates. `allow_open_band=true` permits the use of open-ended age bands.
"""
struct MortalityBasis{M<:AbstractVector}
    mortality::M
    info::mt.TableInfo
    issue_age::Int
    issue_year::Union{Nothing, Int}

    function MortalityBasis(
            t::mt.MortalityTable; issue_age, issue_year = nothing,
            years = nothing, select = true, allow_open_band = false
        )
        info = _mortality_binding_info(t, issue_age)
        isnothing(issue_year) && _calendar_bound(info) &&
            throw(ArgumentError("supply issue_year for cohort or calendar-year mortality"))
        q = mt.rates(t; issue_age, issue_year, years, select, allow_open_band)
        return new{typeof(q)}(q, info, issue_age, issue_year)
    end
end

function SingleLife(
        basis::MortalityBasis; issue_year = basis.issue_year, alive = true,
        fractional_assump = mt.UniformDeaths()
    )
    isnothing(issue_year) || issue_year isa Integer || throw(ArgumentError("invalid issue_year"))
    issue_year == basis.issue_year || !_calendar_bound(basis.info) ||
        throw(ArgumentError("issue_year must match the mortality basis year $(basis.issue_year)"))
    y = isnothing(issue_year) ? nothing : Int(issue_year)
    return SingleLife(basis.mortality, basis.issue_age, alive, fractional_assump, basis.info, y)
end

function SingleLife(
        t::mt.MortalityTable; issue_age = nothing, issue_year = nothing, years = nothing,
        select = true, allow_open_band = false, alive = true, fractional_assump = mt.UniformDeaths()
    )
    info = _mortality_binding_info(t, issue_age)
    q = mt.rates(t; issue_age, issue_year, years, select, allow_open_band)
    y = isnothing(issue_year) ? nothing : Int(issue_year)
    return SingleLife(q, Int(issue_age), alive, fractional_assump, info, y)
end
SingleLife(t::mt.ActuarialTable; kwargs...) =
    throw(ArgumentError("expected annual mortality, got $(mt.tableinfo(t).event). See Experimental.MultipleDecrement."))
