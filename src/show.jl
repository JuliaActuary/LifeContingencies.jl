# Each of these prints on one line, with the source and ages of the rates instead of the rates.

_rates_summary(law, source) = string(law)
_rates_summary(q::AbstractVector, ::Nothing) = "rates for ages $(firstindex(q)):$(lastindex(q))"
_rates_summary(q::AbstractVector, source) = "$(_rates_summary(q, nothing)) from $source"

function Base.show(io::IO, b::MortalityBasis)
    print(io, "MortalityBasis(issue_age=", b.issue_age)
    isnothing(b.issue_year) || print(io, ", issue_year=", b.issue_year)
    return print(io, ", ", _rates_summary(b.mortality, b.info.source), ")")
end

function Base.show(io::IO, l::SingleLife)
    print(io, "SingleLife(issue_age=", l.issue_age)
    isnothing(l.issue_year) || print(io, ", issue_year=", l.issue_year)
    l.alive || print(io, ", alive=false")
    l.fractional_assump isa mt.UniformDeaths || print(io, ", fractional_assump=", l.fractional_assump)
    source = isnothing(l.info) ? nothing : l.info.source
    return print(io, ", ", _rates_summary(l.mortality, source), ")")
end

Base.show(io::IO, l::JointLife) =
    print(io, "JointLife(", first(l.lives), ", ", last(l.lives), "; contingency=", l.contingency, ")")
Base.show(io::IO, lc::LifeContingency) = print(io, "LifeContingency(", lc.life, ", ", lc.int, ")")

# A product prints like the call that makes it, with the options that differ from their defaults.
function _show_product(io, name, ins, options...)
    print(io, name, "(", ins.life, ", ", ins.int)
    isnothing(ins.term) || print(io, ", ", ins.term)
    given = [string(k, "=", v) for (k, v, default) in options if v != default]
    isempty(given) || print(io, "; ", join(given, ", "))
    return print(io, ")")
end
Base.show(io::IO, ins::DeathBenefit) = _show_product(io, "Insurance", ins)
Base.show(io::IO, ins::Endowment) = _show_product(io, "Endowment", ins)
Base.show(io::IO, ins::Annuity) = _show_product(
    io, is_due(ins) ? "AnnuityDue" : "AnnuityImmediate", ins,
    (:certain, ins.certain, 0), (:start_time, ins.start_time, 0), (:frequency, ins.frequency, 1)
)
Base.show(io::IO, p::PricedPolicy) =
    print(io, "PricedPolicy(", p.benefit, ", ", p.premiums, "; premium=", p.premium, ")")
