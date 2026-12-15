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
function SingleLife(
        t::mt.MortalityTable; issue_age = nothing, issue_year = nothing, years = nothing,
        select = true, allow_open_band = false, alive = true, fractional_assump = mt.UniformDeaths()
    )
    issue_age isa Integer || throw(ArgumentError("supply an integer issue_age"))
    info = mt.tableinfo(t)
    info.event === :death && info.basis != mt.ProbabilityBasis.Dependent ||
        throw(ArgumentError("expected standalone mortality"))
    q = mt.rates(t; issue_age, issue_year, years, select, allow_open_band)
    return SingleLife(q, Int(issue_age), alive, fractional_assump, info, issue_year)
end
SingleLife(t::mt.ActuarialTable; kwargs...) =
    throw(ArgumentError("expected annual mortality, got $(mt.tableinfo(t).event). See Experimental.MultipleDecrement."))
