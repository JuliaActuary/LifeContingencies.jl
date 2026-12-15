"""
    StatePayment(f)

A payment at each grid time `t` to anyone in `state`, of amount `f(t, state)`.
"""
struct StatePayment{F}
    f::F
end

"""
    TransitionPayment(f; settle=identity)

A payment on each one-step transition `from → to` over `interval`, of amount
`f(interval, from, to)`, paid at `settle(interval.stop)`. Self-transitions (`from == to`) are
included, which is how accrual over a period is expressed.
"""
struct TransitionPayment{F, S}
    f::F
    settle::S
end
TransitionPayment(f; settle = identity) = TransitionPayment(f, settle)
settlement(c, t) = t
function settlement(c::TransitionPayment, t)
    date = c.settle(t)
    isfinite(date) && date >= t || throw(ArgumentError("invalid settlement date $date for edge ending at $t"))
    return date
end
# Discount only the claim to its contractual date. Continuation is always
# discounted to the next observation. Shared with the small-state traversal.
_grid_edge(c, t) = c.settle === identity || (c.settle === ceil && t isa Integer)
edge_value(::StatePayment, interval, from, to, curve, d) = false
@inline function edge_value(c::TransitionPayment, interval, from, to, curve, d)
    amount = transition_amount(c, interval, from, to)
    _grid_edge(c, interval.stop) && return amount * d
    iszero(amount) && return amount * d
    date = settlement(c, interval.stop)
    factor = date == interval.stop ? d : discount(curve, interval.start, date)
    return amount * factor
end

"""
    CertainPayment(times, amounts)

Payments of `amounts` at `times`, independent of state. They are valued directly by
discounting, so they need no occupancy and never take a `terminal` value.
"""
struct CertainPayment{T, A}
    times::T
    amounts::A
    function CertainPayment(times, amounts)
        length(times) == length(amounts) ||
            throw(ArgumentError("CertainPayment needs one amount per time; got $(length(times)) times and $(length(amounts)) amounts"))
        all(isfinite, times) && all(isfinite, amounts) || throw(ArgumentError("nonfinite certain payment"))
        return new{typeof(times), typeof(amounts)}(times, amounts)
    end
end

edge_value(::CertainPayment, interval, from, to, curve, d) = false

const Component = Union{StatePayment, TransitionPayment, CertainPayment}

# The amount each component pays in each channel. `false` is Julia's strong zero: it adds
# and multiplies as zero without changing the other operand's type.
function checked_payment(x)
    isfinite(x) || throw(ArgumentError("nonfinite payment"))
    return x
end
state_amount(c::StatePayment, t, state) = checked_payment(c.f(t, state))
state_amount(::Union{TransitionPayment, CertainPayment}, t, state) = false
transition_amount(c::TransitionPayment, interval, from, to) = checked_payment(c.f(interval, from, to))
transition_amount(::Union{StatePayment, CertainPayment}, interval, from, to) = false

function certain_value(c::CertainPayment, curve, t, ::Type{T}; include_now::Bool) where {T}
    return sum(zip(c.times, c.amounts); init = zero(T)) do (τ, amount)
        τ > t || (include_now && τ == t) ? amount * discount(curve, t, τ) : zero(T)
    end
end
