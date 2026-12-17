"""
    project(contract, model; grid, initial, history=false, numbertype=Float64)

Project `contract`'s expected cash flows over `grid`, starting from the distribution
`initial` (`state => probability` pairs; use `[state => 1.0]` for a known state) at
`grid[1]`. Returns a [`Projection`](@ref).

Reachable states are discovered from `initial` by following [`transitions`](@ref). Each row
is validated as it is used. `numbertype` is the number type for occupancy and amounts, for
example `BigFloat` or a dual-number type.
"""
function project(contract::NamedTuple, model; grid, initial, history::Bool = false, numbertype::Type = Float64)
    check_contract(contract)
    check_grid(model, grid)
    start = distribution_pairs(initial)
    check_distribution(start)
    S = mapreduce(typeof ∘ first, typejoin, start)
    # the state and number types are only known here, so specialize the work on them
    return project_states(contract, model, grid, start, state_index(model, S), numbertype, history)
end

function project_states(contract, model, grid, start, index, ::Type{T}, history) where {T}
    S = eltype(index.states)
    n = length(grid)
    amounts = map(_ -> Vector{T}(undef, n), contract)
    occupancy = history ? Vector{Dict{S, T}}(undef, n) : nothing
    _, final = forward(nothing, contract, model, grid, start, index, T) do _, k, due, current
        map((a, d) -> (a[k] = d; nothing), amounts, due)
        isnothing(occupancy) || (occupancy[k] = snapshot(index, current))
        return nothing
    end
    cashflows = map((c, a) -> component_cashflows(c, a, grid), contract, amounts)
    return Projection(cashflows, snapshot(index, final), occupancy)
end

# The forward recursion behind `project` and `present_values`. At each grid time it calls
# `step(acc, k, due, occupancy)`, where `due` holds each component's payments at `grid[k]`:
# state payments for the occupancy then, and transition payments for the interval ending
# then. It returns the last `acc` and the occupancy at the last grid time.
function forward(step, acc, contract, model, grid, start, index, ::Type{T}) where {T}
    current, spare = occupancy(index, T), occupancy(index, T)
    for (state, p) in start
        current = add(current, position!(index, state), p)
    end
    nothing_due = map(_ -> zero(T), contract)
    n = length(grid)
    due = nothing_due
    for k in 1:n
        t = grid[k]
        for i in positions(current)
            p = mass(current, i)
            iszero(p) && continue
            due = add_state_amounts(due, contract, p, t, index.states[i])
        end
        acc = step(acc, k, due, current)
        k == n && break
        next, due = advance(spare, current, contract, model, Interval(t, grid[k + 1]), index, nothing_due, T)
        current, spare = next, cleared(current)
    end
    return acc, current
end

# Move the mass in `current` over `interval` into the empty `next`, adding the transition
# payments for the interval to `due`.
# Inline this barrier so that a contract containing only state and certain
# rewards drops the unused transition-payment arithmetic in the inner loop.
@inline function advance(next, current, contract, model, interval, index, due, ::Type{T}) where {T}
    for i in positions(current)
        p = mass(current, i)
        iszero(p) && continue
        state = index.states[i]
        next, due = fold_row((next, due), transitions(model, interval, state), state, interval, T) do (next, due), next_state, q
            (add(next, position!(index, next_state), p * q), add_transition_amounts(due, contract, p * q, interval, state, next_state))
        end
    end
    return next, due
end

add_state_amounts(due, contract, p, t, state) =
    map((d, c) -> d + p * state_amount(c, t, state), due, contract)
add_transition_amounts(due, contract, pq, interval, from, to) =
    map((d, c) -> d + pq * transition_amount(c, interval, from, to), due, contract)

component_cashflows(::StatePayment, amounts, grid) = [Cashflow(amounts[k], grid[k]) for k in eachindex(grid)]
function component_cashflows(c::TransitionPayment, amounts, grid)
    dates = [settlement(c, grid[k]) for k in 2:length(grid)]
    issorted(dates) || throw(ArgumentError("settlement dates must be nondecreasing"))
    flows = [Cashflow(amounts[k + 1], dates[k]) for k in eachindex(dates)]
    j = 0
    for cf in flows
        if j > 0 && flows[j].time == cf.time
            flows[j] = Cashflow(flows[j].amount + cf.amount, cf.time)
        else
            j += 1
            flows[j] = cf
        end
    end
    return resize!(flows, j)
end
component_cashflows(c::CertainPayment, amounts, grid) =
    [Cashflow(amount, τ) for (τ, amount) in zip(c.times, c.amounts) if τ >= first(grid)]

"""
    present_values(contract, model, curve; grid, initial, numbertype=Float64)

The expected present value at `grid[1]` of each of `contract`'s components, starting from the
distribution `initial` (`state => probability` pairs) at `grid[1]`. Returns a `NamedTuple`
keyed by component name.

The values include the payments scheduled at `grid[1]`, so they equal `Σᵢ πᵢ V⁻ᵢ` from
[`policy_values`](@ref) with `terminal = 0`. They are discounted with
`discount(curve, grid[1], t)`, and certain components are valued directly, as in
`policy_values`. One forward pass computes them without storing cash flows or values by
state. `numbertype` is the number type for occupancy and values.
"""
function present_values(contract::NamedTuple, model, curve; grid, initial, numbertype::Type = Float64)
    check_contract(contract)
    check_grid(model, grid)
    start = distribution_pairs(initial)
    check_distribution(start)
    S = mapreduce(typeof ∘ first, typejoin, start)
    # the state and number types are only known here, so specialize the work on them
    return discount_states(contract, model, curve, grid, start, state_index(model, S), numbertype)
end

function discount_states(contract, model, curve, grid, start, index, ::Type{T}) where {T}
    t₀ = first(grid)
    values = map(_ -> zero(T), contract)
    if needs_occupancy(contract)
        values, _ = forward(values, contract, model, grid, start, index, T) do acc, k, due, _
            t = grid[k]
            d = discount(curve, t₀, t)
            map((v, x, c) -> v + discounted(c, x, curve, t₀, t, d), acc, due, contract)
        end
    end
    return map((c, v) -> component_before(c, v, curve, t₀, T), contract, values)
end
