"""
    policy_values(contract, model, curve; grid, terminal, roots=states(model), history=false, numbertype=Float64)

Value `contract` by state at `grid[1]`, discounting on `curve` with interval factors
`discount(curve, tₖ, tₖ₊₁)`. Returns a [`PolicyValues`](@ref) for each state in `roots`.

Payment phases:
- Transition rewards belong to the step in which they occur. Their settlement may be later.
- `b(t)` is every payment scheduled at `t`: state payments for the occupied state, plus
  certain payments.
- `V⁻(t)` is the value before `b(t)`, and `V⁺(t) = V⁻(t) - b(t)`.
- State and transition components follow
  `V⁻ₖ(i) = bₖ(i) + v(tₖ, tₖ₊₁) Σⱼ Pₖ(i,j) (rₖ(i,j) + V⁻ₖ₊₁(j))`, with
  `V⁻ₙ(i) = bₙ(i) + terminal(i)` at the final grid date. Here `tₖ = grid[k]`,
  `v(s,t) = discount(curve, s, t)`, and `rₖ(i,j)` is the transition amount valued at the end of the interval.
  State components have `rₖ = 0`; transition components have `bₖ = 0`.
- Certain components are valued directly at every date: `Σ_{τ ≥ t} v(t,τ) aτ` before the
  payments at `t` and `Σ_{τ > t}` after. They are the same in every state.

`terminal` supplies `V⁺` at the last grid time for each state or transition component: a
`NamedTuple` of functions of the state, keyed by component name. `terminal = 0` sets every
one to zero. Certain components never take a terminal value. A terminal value of zero is
justified only by maturity, termination, or a deliberate truncation.

`roots` defaults to `states(model)` and must be passed when `states` isn't defined for
`model`. With `history = true`, values are also kept for every state reachable from the
roots at every grid time.
"""
function policy_values(contract::NamedTuple, model, curve; grid, terminal, roots = nothing, history::Bool = false, numbertype::Type = Float64)
    check_grid(model, grid)
    check_contract(contract, grid)
    terminal_values = terminal_functions(contract, terminal)
    roots = collect(resolve_roots(model, roots))
    isempty(roots) && throw(ArgumentError("`roots` is empty"))
    S = mapreduce(typeof, typejoin, roots)
    # the state and number types are only known here, so specialize the work on them
    return value_states(contract, model, curve, grid, terminal_values, roots, state_index(model, S), numbertype, history)
end

function value_states(contract, model, curve, grid, terminal_values, roots, index, ::Type{T}, history) where {T}
    frontiers = reachable_frontiers(contract, model, grid, index, unique!([position!(index, state) for state in roots]), T)
    records = Vector{Any}(undef, history ? length(grid) : 1)
    backward(records, contract, model, curve, grid, terminal_values, frontiers, index, T) do records, k, after, before
        k <= length(records) && (records[k] = values_at(contract, after, before, frontiers[k], index, curve, grid[k], T))
        return records
    end
    start = first(records)
    return PolicyValues(Dict(state => v.before for (state, v) in start), Dict(state => v.after for (state, v) in start),
        history ? [r for r in records] : nothing)
end

# The backward recursion behind `policy_values`, the mirror of `forward`. From the last grid time
# to the first it calls `step(acc, k, after, before)`, with every component's value by state
# position after and before the payments at `grid[k]`. Only the entries for `frontiers[k]` belong
# to that time: the others are left over, so that a step costs time in the states it values.
function backward(step, acc, contract, model, curve, grid, terminal_values, frontiers, index, ::Type{T}) where {T}
    nothing_left = map(_ -> zero(T), contract)
    after, now, next = ntuple(_ -> fill(nothing_left, length(index.states)), 3)
    for k in length(grid):-1:1
        t, stop = grid[k], grid[min(k + 1, length(grid))]
        stepping = k < length(grid) && needs_occupancy(contract)
        d = stepping ? discount(curve, t, stop) : one(T)
        for i in frontiers[k]
            state = index.states[i]
            rest = if stepping
                expected_next(contract, model, next, Interval(t, stop), state, index, curve, d, T)
            elseif k == length(grid)
                map(f -> f(state), terminal_values)
            else
                nothing_left
            end
            after[i] = rest
            now[i] = map((v, c) -> v + state_amount(c, t, state), rest, contract)
        end
        acc = step(acc, k, after, now)
        now, next = next, now
    end
    return acc
end

# Each component's expected transition payment and next value, one step on from `state`.
function expected_next(contract, model, values, interval, state, index, curve, d, ::Type{T}) where {T}
    return fold_row(map(_ -> zero(T), contract), transitions(model, interval, state), state, interval, T) do acc, next_state, q
        next = values[position!(index, next_state)]
        map((a, c, v) -> a + q * (edge_value(c, interval, state, next_state, curve, d) + d * v), acc, contract, next)
    end
end

const CONTRACT_SHAPE = "a contract is a NamedTuple of StatePayment, TransitionPayment and CertainPayment components; the empty contract is (;)"

project(contract, model; kwargs...) = throw(ArgumentError(CONTRACT_SHAPE * "; got $(typeof(contract))"))
policy_values(contract, model, curve; kwargs...) = throw(ArgumentError(CONTRACT_SHAPE * "; got $(typeof(contract))"))

function resolve_roots(model, ::Nothing)
    hasmethod(states, Tuple{typeof(model)}) ||
        throw(ArgumentError("pass `roots`, or define `states(::$(typeof(model)))`"))
    return states(model)
end
resolve_roots(model, roots) = roots

function terminal_functions(contract, terminal::Number)
    iszero(terminal) ||
        throw(ArgumentError("`terminal` must be 0 or a NamedTuple of functions of the state, one for each state or transition component"))
    return map(_ -> zero_terminal, contract)
end

function terminal_functions(contract, terminal::NamedTuple)
    for name in keys(terminal)
        haskey(contract, name) || throw(ArgumentError("`terminal` names `$name`, which is not a contract component"))
        contract[name] isa CertainPayment &&
            throw(ArgumentError("`terminal` names `$name`, a CertainPayment; certain payments are valued directly and take no terminal value"))
    end
    functions = map(keys(contract), values(contract)) do name, c
        c isa CertainPayment && return zero_terminal
        f = get(terminal, name, nothing)
        isnothing(f) && throw(ArgumentError("`terminal` has no value for component `$name`"))
        return f
    end
    return NamedTuple{keys(contract)}(functions)
end

terminal_functions(contract, terminal) =
    throw(ArgumentError("`terminal` must be 0 or a NamedTuple of functions of the state; got $(typeof(terminal))"))

zero_terminal(state) = false

# The positions reachable at each grid time, stored back to back: those at grid time `k` are
# `positions[ranges[k]]`.
struct Frontiers
    positions::Vector{Int}
    ranges::Vector{UnitRange{Int}}
end

Base.getindex(f::Frontiers, k) = view(f.positions, f.ranges[k])

function reachable_frontiers(contract, model, grid, index, roots, ::Type{T}) where {T}
    positions = copy(roots)
    ranges = [1:length(positions)]
    needs_occupancy(contract) || return Frontiers(positions, fill(only(ranges), length(grid)))
    marked = Int[]
    for k in 1:(length(grid) - 1)
        interval = Interval(grid[k], grid[k + 1])
        found = length(positions)
        for r in ranges[k]
            state = index.states[positions[r]]
            fold_row(nothing, transitions(model, interval, state), state, interval, T) do _, next_state, _
                j = position!(index, next_state)
                grow!(marked, j)
                if marked[j] != k + 1
                    marked[j] = k + 1
                    push!(positions, j)
                end
                return nothing
            end
        end
        push!(ranges, (found + 1):length(positions))
    end
    return Frontiers(positions, ranges)
end

function values_at(contract, after, before, positions, index, curve, t, ::Type{T}) where {T}
    return Dict(
        map(positions) do i
            index.states[i] => (
                before = map((c, v) -> component_value(c, v, curve, t, T, true), contract, before[i]),
                after = map((c, v) -> component_value(c, v, curve, t, T, false), contract, after[i]),
            )
        end
    )
end

# Certain payments are valued directly; the recursion gives the others.
component_value(::Union{StatePayment, TransitionPayment}, v, curve, t, T, include_now) = v
component_value(c::CertainPayment, v, curve, t, T, include_now) = certain_value(c, curve, t, T; include_now)
