_calendar_bound(info::mt.TableInfo) =
    info.time_basis == mt.TimeBasis.Cohort || any(a -> a.name === :calendar_year, info.axes)

# A cohort fixes the calendar year for each starting age.
function _default_issue_year(info::mt.TableInfo, issue_age, issue_year)
    isnothing(issue_year) && info.time_basis == mt.TimeBasis.Cohort || return issue_year
    return info.base_year + issue_age - info.anchor_age
end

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
the basis shares the rates and table information. The fields are fixed. Treat the
shared rate vector as read-only.

A cohort fixes the calendar year for each starting age, so `issue_year` defaults to
that year and a conflicting one raises an error. A table with a calendar-year axis
requires `issue_year`. For an age- or duration-based period table it is optional.
`years` limits the path to the requested number of policy years. `select=false` uses
ultimate rates. `allow_open_band=true` permits the use of open-ended age bands.
"""
mutable struct MortalityBasis{M<:AbstractVector}
    # Reference identity keeps the entire selection, including TableInfo, shared.
    const mortality::M
    const info::mt.TableInfo
    const issue_age::Int
    const issue_year::Union{Nothing, Int}

    @inline function MortalityBasis(
            t::mt.MortalityTable; issue_age, issue_year = nothing,
            years = nothing, select = true, allow_open_band = false
        )
        info = _mortality_binding_info(t, issue_age)
        issue_year = _default_issue_year(info, issue_age, issue_year)
        isnothing(issue_year) && _calendar_bound(info) &&
            throw(ArgumentError("supply issue_year for calendar-year mortality"))
        q = mt.rates(t; issue_age, issue_year, years, select, allow_open_band)
        # Specialize the common case on the table's known vector type. A checked
        # path can also have a narrower element type than the source vector.
        if q isa typeof(t.ultimate)
            return new{typeof(t.ultimate)}(q, info, issue_age, issue_year)
        end
        return new{typeof(q)}(q, info, issue_age, issue_year)
    end
end

# A vector or law carries no table metadata. Store it inline with its issue age.
struct DirectMortality{M}
    mortality::M
    issue_age::Int
end

function _issue_year(basis, year)
    isnothing(year) || year isa Integer || throw(ArgumentError("invalid issue_year"))
    if basis isa MortalityBasis && year != basis.issue_year && _calendar_bound(basis.info)
        throw(ArgumentError("issue_year must match the mortality basis year $(basis.issue_year)"))
    end
    return isnothing(year) ? nothing : Int(year)
end
