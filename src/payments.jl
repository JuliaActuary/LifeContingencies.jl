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
# The value at `origin` of `amount` from the edge ending at `t`, or scheduled at `t`, where `d`
# discounts from `t`. Only an edge settled later than `t` needs a second discount factor. The
# first test compares types, so the compiler removes it.
on_grid(c, t) = true
on_grid(c::TransitionPayment, t) = c.settle === identity || (c.settle === ceil && t isa Integer)
@inline function discounted(c, amount, curve, origin, t, d)
    (on_grid(c, t) || iszero(amount)) && return amount * d
    date = settlement(c, t)
    return amount * (date == t ? d : discount(curve, origin, date))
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
edge_value(c, interval, from, to, curve, d) =
    discounted(c, transition_amount(c, interval, from, to), curve, interval.start, interval.stop, d)

function certain_value(c::CertainPayment, curve, t, ::Type{T}; include_now::Bool) where {T}
    return sum(zip(c.times, c.amounts); init = zero(T)) do (τ, amount)
        τ > t || (include_now && τ == t) ? amount * discount(curve, t, τ) : zero(T)
    end
end
