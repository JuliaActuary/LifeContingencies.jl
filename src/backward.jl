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
    check_contract(contract)
    check_grid(model, grid)
    terminal_values = terminal_functions(contract, terminal)
    roots = collect(resolve_roots(model, roots))
    isempty(roots) && throw(ArgumentError("`roots` is empty"))
    S = mapreduce(typeof, typejoin, roots)
    # the state and number types are only known here, so specialize the work on them
    return value_states(contract, model, curve, grid, terminal_values, roots, state_index(model, S), numbertype, history)
end

function value_states(contract, model, curve, grid, terminal_values, roots, index, ::Type{T}, history) where {T}
    root_positions = unique!([position!(index, state) for state in roots])
    n = length(grid)
    frontiers = needs_occupancy(contract) ? reachable_frontiers(model, grid, index, root_positions, T) :
        Frontiers(root_positions, fill(1:length(root_positions), n))
    V_next = map(_ -> zeros(T, length(index.states)), contract)
    V_current = map(_ -> zeros(T, length(index.states)), contract)
    records = history ? Vector{Any}(undef, n) : nothing
    t = grid[n]
    for i in frontiers[n]
        state = index.states[i]
        map((c, v, f) -> (v[i] = state_amount(c, t, state) + terminal_value(f, state); nothing), contract, V_next, terminal_values)
    end
    history && (records[n] = values_at(contract, V_next, frontiers[n], index, curve, t, T))
    if needs_occupancy(contract)
        for k in (n - 1):-1:1
            interval = Interval(grid[k], grid[k + 1])
            d = discount(curve, grid[k], grid[k + 1])
            for i in frontiers[k]
                state = index.states[i]
                acc = expected_next(contract, model, V_next, interval, state, index, curve, d, T)
                store_values!(V_current, acc, contract, i, grid[k], state)
            end
            history && (records[k] = values_at(contract, V_current, frontiers[k], index, curve, grid[k], T))
            V_current, V_next = V_next, V_current
        end
    elseif history
        for k in 1:(n - 1)
            records[k] = values_at(contract, V_next, frontiers[k], index, curve, grid[k], T)
        end
    end
    at_start = values_at(contract, V_next, root_positions, index, curve, first(grid), T)
    before = Dict(state => v.before for (state, v) in at_start)
    after = Dict(state => v.after for (state, v) in at_start)
    return PolicyValues(before, after, isnothing(records) ? nothing : [r for r in records])
end

# Each component's expected transition payment and next value, one step on from `state`.
expected_next(contract, model, V, interval, state, index, curve, d, ::Type{T}) where {T} =
    fold_row(map(_ -> zero(T), contract), transitions(model, interval, state), state, interval, T) do acc, next_state, q
    j = position!(index, next_state)
    map((a, c, v) -> a + q * (edge_value(c, interval, state, next_state, curve, d) + d * v[j]), acc, contract, V)
end

function store_values!(V, acc, contract, i, t, state)
    map((v, a, c) -> (v[i] = state_amount(c, t, state) + a; nothing), V, acc, contract)
    return nothing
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
    return map(c -> c isa CertainPayment ? nothing : zero_terminal, contract)
end

function terminal_functions(contract, terminal::NamedTuple)
    for name in keys(terminal)
        haskey(contract, name) || throw(ArgumentError("`terminal` names `$name`, which is not a contract component"))
        contract[name] isa CertainPayment &&
            throw(ArgumentError("`terminal` names `$name`, a CertainPayment; certain payments are valued directly and take no terminal value"))
    end
    functions = map(keys(contract), values(contract)) do name, c
        c isa CertainPayment && return nothing
        haskey(terminal, name) || throw(ArgumentError("`terminal` has no value for component `$name`"))
        return terminal[name]
    end
    return NamedTuple{keys(contract)}(functions)
end

terminal_functions(contract, terminal) =
    throw(ArgumentError("`terminal` must be 0 or a NamedTuple of functions of the state; got $(typeof(terminal))"))

zero_terminal(state) = false
terminal_value(::Nothing, state) = false
terminal_value(f, state) = f(state)

# The positions reachable at each grid time, stored back to back: those at grid time `k` are
# `positions[ranges[k]]`.
struct Frontiers
    positions::Vector{Int}
    ranges::Vector{UnitRange{Int}}
end

Base.getindex(f::Frontiers, k) = view(f.positions, f.ranges[k])

function reachable_frontiers(model, grid, index, roots, ::Type{T}) where {T}
    positions = copy(roots)
    ranges = [1:length(roots)]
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

function values_at(contract, V, positions, index, curve, t, ::Type{T}) where {T}
    return Dict(
        map(positions) do i
            state = index.states[i]
            before = map((c, v) -> component_before(c, v[i], curve, t, T), contract, V)
            after = map((c, b) -> component_after(c, b, t, state, curve, T), contract, before)
            state => (before = before, after = after)
        end
    )
end

component_before(::Union{StatePayment, TransitionPayment}, v, curve, t, T) = v
component_before(c::CertainPayment, v, curve, t, T) = certain_value(c, curve, t, T; include_now = true)
component_after(c::StatePayment, before, t, state, curve, T) = before - c.f(t, state)
component_after(::TransitionPayment, before, t, state, curve, T) = before
component_after(c::CertainPayment, before, t, state, curve, T) = certain_value(c, curve, t, T; include_now = false)
