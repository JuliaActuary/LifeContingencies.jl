"""
    LifeContingencies.Experimental

A finite-state engine for contingent payments: a model supplies one-step transition rows over
a time grid, a contract is a `NamedTuple` of payment components, and the engine projects
expected cash flows forward ([`project`](@ref)), values them from a starting distribution
([`present_values`](@ref)), or values them backward by state ([`policy_values`](@ref)).

These interfaces are experimental and may change in minor releases.
"""
module Experimental

using FinanceCore: Cashflow, discount

export Interval, transitions, states,
    StatePayment, TransitionPayment, CertainPayment,
    project, present_values, policy_values, condition

# Probabilities must be nonnegative. A row or distribution must sum to one up to rounding: at
# most this many units in the last place of each probability's type, per entry. Nothing is
# rescaled, so a row that passes moves mass only by rounding.
const ROUNDING_ULPS = 8
rounding_slack(p) = ROUNDING_ULPS * eps(float(typeof(p)))

"""
    Interval(start, stop)

One step of a time grid, from `start` to `stop` in curve time. Models receive it in
[`transitions`](@ref), and transition payments receive it in their amount function.
"""
struct Interval{T<:Real}
    start::T
    stop::T
end

"""
    transitions(model, interval::Interval, state)

The one-step row of `model` from `state` over `interval`: an iterable of
`next_state => probability` pairs. The engine reads each row once, so it may be an iterator
that can be read only once. Every state of a model must have the same type.

Probabilities must be nonnegative, and they must sum to one up to rounding: within eight
units in the last place of their type for each entry. The engine checks each row it uses and
throws an `ArgumentError` for one that fails; it never rescales a row. Compute a complement
such as `1 - p - q` with care, or clamp it at zero, since rounding can make it negative.

Define a method for each model type. It must be pure: the engine may call it more than once
with the same arguments. A model that supports only some intervals, such as whole months,
should throw an `ArgumentError` for the others.
"""
function transitions end

"""
    states(model)

Optional: every state of `model`. [`policy_values`](@ref) uses them as its default `roots`.

When they are a tuple, the engine also indexes states by their place in it, comparing states
rather than hashing them, which is faster for a model with a few states. A row that reaches a
state outside the tuple then throws an `ArgumentError`.
"""
function states end

include("payments.jl")

"""
    Projection

The result of [`project`](@ref).

- `cashflows`: a `NamedTuple` with a vector of `FinanceCore.Cashflow`s for each component.
  State payments are dated at every grid time, transition payments at every grid time after
  the first, and certain payments at their own times from the first grid time on.
- `final`: occupancy at the last grid time, as a `Dict` of state to probability.
- `history`: occupancy at every grid time when requested, otherwise `nothing`.
"""
struct Projection{C,S,T}
    cashflows::C
    final::Dict{S,T}
    history::Union{Nothing,Vector{Dict{S,T}}}
end

"""
    PolicyValues

The result of [`policy_values`](@ref).

- `before`: for each root state, a `NamedTuple` of component values at the first grid time,
  before the payments scheduled then (V⁻).
- `after`: the same values after those payments (V⁺).
- `history`: when requested, one `Dict` per grid time from each reachable state to
  `(before = ..., after = ...)`; otherwise `nothing`.
"""
struct PolicyValues{S,V,H}
    before::Dict{S,V}
    after::Dict{S,V}
    history::H
end

# Integer positions for the states the engine has met so far.
struct StateIndex{S}
    position::Dict{S,Int}
    states::Vector{S}
end

StateIndex{S}() where {S} = StateIndex{S}(Dict{S,Int}(), S[])

function position!(index::StateIndex, state)
    i = get(index.position, state, 0)
    if i == 0
        push!(index.states, state)
        i = index.position[state] = length(index.states)
    end
    return i
end

# Positions for a model that lists its states in a tuple: each state's place in the tuple,
# found by comparison rather than by hashing.
struct ListedIndex{S,N}
    states::NTuple{N,S}
end

function position!(index::ListedIndex, state)
    i = findfirst(isequal(state), index.states)
    isnothing(i) && throw(ArgumentError("$state is not one of the model's states $(index.states)"))
    return i
end

state_index(model, ::Type{S}) where {S} = index_for(listed_states(model), S)
index_for(listed::Tuple, ::Type) = ListedIndex(listed)
index_for(::Any, ::Type{S}) where {S} = StateIndex{S}()
listed_states(model) = hasmethod(states, Tuple{typeof(model)}) ? states(model) : nothing

function grow!(v::Vector, n)
    while length(v) < n
        push!(v, zero(eltype(v)))
    end
    return v
end

# Probability mass by state position. `positions` lists the positions given mass since the
# last `clear!`, so a step costs time in the states it touches rather than in every state
# met so far.
struct Occupancy{T}
    mass::Vector{T}
    listed::Vector{Bool}
    positions::Vector{Int}
end

Occupancy{T}() where {T} = Occupancy{T}(T[], Bool[], Int[])

function add!(o::Occupancy, i, p)
    grow!(o.mass, i)
    grow!(o.listed, i)
    if !o.listed[i]
        o.listed[i] = true
        push!(o.positions, i)
    end
    o.mass[i] += p
    return nothing
end

function clear!(o::Occupancy)
    for i in o.positions
        o.mass[i] = zero(eltype(o.mass))
        o.listed[i] = false
    end
    empty!(o.positions)
    return nothing
end

# What the forward pass needs from a distribution over state positions. A model that lists its
# states keeps the mass in a tuple, so a step allocates and tracks nothing.
occupancy(::StateIndex, ::Type{T}) where {T} = Occupancy{T}()
occupancy(::ListedIndex{S,N}, ::Type{T}) where {S,N,T} = ntuple(_ -> zero(T), Val(N))
positions(o::Occupancy) = o.positions
positions(::NTuple{N}) where {N} = Base.OneTo(N)
mass(o::Occupancy, i) = o.mass[i]
mass(o::Tuple, i) = o[i]
add(o::Occupancy, i, p) = (add!(o, i, p); o)
add(o::Tuple, i, p) = Base.setindex(o, oftype(o[i], o[i] + p), i)
cleared(o::Occupancy) = (clear!(o); o)
cleared(o::Tuple) = map(zero, o)

snapshot(index, o) = Dict(index.states[i] => mass(o, i) for i in positions(o) if !iszero(mass(o, i)))

distribution_pairs(d::AbstractDict) = collect(d)
distribution_pairs(d::AbstractVector{<:Pair}) = d
distribution_pairs(d) =
    throw(ArgumentError("a distribution is a collection of `state => probability` pairs, such as `[state => 1.0]`; got $(typeof(d))"))

function check_distribution(pairs)
    isempty(pairs) && throw(ArgumentError("the initial distribution is empty"))
    for (state, p) in pairs
        p < 0 && throw(ArgumentError("negative initial probability $p for state $state"))
    end
    total = sum(last, pairs)
    abs(total - 1) <= sum(rounding_slack ∘ last, pairs) || throw(ArgumentError("initial probabilities sum to $total, not 1"))
    return nothing
end

check_grid(model, grid) = check_grid(grid)
function check_grid(grid)
    isempty(grid) && throw(ArgumentError("the grid is empty"))
    # Strict order between finite endpoints guarantees finite interior dates.
    isfinite(first(grid)) && isfinite(last(grid)) || throw(ArgumentError("grid times must be finite"))
    for k in firstindex(grid):lastindex(grid)-1
        grid[k] < grid[k+1] || throw(ArgumentError("grid times must increase strictly; got $(grid[k]) then $(grid[k+1])"))
    end
    return nothing
end

function check_contract(contract::NamedTuple, grid)
    for (name, c) in pairs(contract)
        c isa Component ||
            throw(ArgumentError("contract component `$name` is a $(typeof(c)); use StatePayment, TransitionPayment or CertainPayment"))
        # a settlement rule must hold at every date, whatever the amounts
        on_grid(c, first(grid)) || foreach(t -> settlement(c, t), Iterators.drop(grid, 1))
    end
    return nothing
end

# Read `row` once, checking it as it goes, and fold `f(acc, next_state, q)` over its edges
# with nonzero probability. `foldl` unrolls a row that is a tuple, but Julia 1.10 needs the hint
# to inline what it calls.
function fold_row(f, acc, row, state, interval, ::Type{T}) where {T}
    acc, total, slack = foldl(row; init = (acc, zero(T), zero(T))) do (acc, total, slack), (next_state, q)
        @inline
        q < 0 && throw(ArgumentError("negative probability $q for $state → $next_state over $interval"))
        return (iszero(q) ? acc : f(acc, next_state, q), total + q, slack + rounding_slack(q))
    end
    abs(total - 1) <= slack || throw(ArgumentError("transition probabilities from $state over $interval sum to $total, not 1"))
    return acc
end

needs_occupancy(contract) = any(c -> !(c isa CertainPayment), values(contract))

include("forward.jl")

include("backward.jl")

"""
    condition(distribution, event)

Restrict `distribution` (`state => probability` pairs) to the states where `event(state)` is
true, and renormalize. Throws a `DomainError` when the event has probability zero.
"""
function condition(distribution, event)
    kept = [state => p for (state, p) in distribution_pairs(distribution) if event(state)]
    total = sum(last, kept; init=0)
    iszero(total) && throw(DomainError(total, "cannot condition on an event of probability zero"))
    return [state => p / total for (state, p) in kept]
end

include("decrements.jl")
end # module Experimental
