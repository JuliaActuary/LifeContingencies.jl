# How many periods after `start_time` the first payment falls.
first_period(::Due) = 0
first_period(::Immediate) = 1

# Installment k is paid at start_time + (k - 1 + first_period) / frequency. Counting
# installments in whole numbers keeps the schedule exact at any frequency.
function schedule(ins::Annuity, life = ins.life)
    horizon = omega(life)
    in_term = isnothing(ins.term) ? nothing : Base.checked_mul(ins.term, ins.frequency)
    isnothing(in_term) && isinf(horizon) &&
        throw(DomainError(horizon, "parametric mortality never reaches extinction, so a life annuity needs a `term`"))
    guaranteed = isnothing(in_term) ? Base.checked_mul(ins.certain, ins.frequency) : min(Base.checked_mul(ins.certain, ins.frequency), in_term)
    step = 1 / ins.frequency
    first_date = ins.start_time + first_period(ins.kind) * step
    # enough installment dates for the term, or to pass the end of the mortality assumption
    available = isnothing(in_term) ? max(0, ceil(Int, (horizon - first_date) * ins.frequency) + 1) : in_term
    dates = range(first_date; step, length = max(available, guaranteed))
    # installments due no later than the end of the mortality assumption
    covered = isinf(horizon) ? in_term : searchsortedlast(dates, horizon)
    contingent_end = isnothing(in_term) ? covered : min(in_term, covered)
    # whether life-contingent installments carry on past the end of the assumption
    continues = isnothing(in_term) || in_term > max(covered, guaranteed)
    return (; times = dates[1:max(guaranteed, contingent_end)], guaranteed, continues, horizon)
end

# The last date on which a payment can depend on survival, or `nothing` for a contract for life.
last_contingent_date(ins::Insurance) = ins.term
function last_contingent_date(ins::Annuity)
    isnothing(ins.term) && return nothing
    ins.term <= ins.certain && return -Inf   # every installment is guaranteed
    return ins.start_time + (ins.term * ins.frequency - 1 + first_period(ins.kind)) / ins.frequency
end

# An observation replaces the projection from issue, so a rate of one before `time` no longer
# shows that the contingency ends within the mortality assumption. A contract for life runs to
# the end of the assumption.
function check_observation(ins, life, time, state, phase)
    (isnothing(state) || !active(life, state)) && return nothing
    horizon = omega(life)
    stop = last_contingent_date(ins)
    runs_on = isnothing(stop) ? time < horizon :
        stop > horizon && (stop > time || (stop == time && is_due(ins) && phase === :before))
    runs_on && !extinct(life, horizon, time, state) && throw(DomainError(time,
        "with state $(repr(state)) at time $time, the contract continues past the end of the mortality assumption at duration $horizon (attained age(s) $(support_ages(life, horizon))); supply rates that cover the contract or have a rate of 1 from time $time on, or give the contract a shorter term"))
    return nothing
end

# The union of annual prefix ranges and integer queries is still an integer range.
# Preserve it rather than sorting copies and invoking fractional-age mortality methods.
yearly_grid(grid::AbstractRange) = first(grid) == 0 && step(grid) == 1 && isinteger(last(grid))
yearly_grid(grid) = false
function policy_grid(bgrid, pgrid, query_times, known_state)
    if yearly_grid(bgrid) && yearly_grid(pgrid)
        start = known_state ? first(query_times) : 0
        return start:Int(max(last(bgrid), last(pgrid), last(query_times)))
    end
    grid = sort!(unique!([collect(bgrid); collect(pgrid); query_times]))
    return known_state ? filter(t -> t >= first(query_times), grid) : grid
end

# Projection loops can accumulate more than a few ulps of date drift. Use a small
# period-based tolerance, retaining four ulps for lower-precision inputs. The
# half-period cap prevents snapping across distinct payments.
function valuation_time(ins::Insurance, time)
    dates = timepoints(ins)
    T = promote_type(typeof(time), eltype(dates))
    isempty(dates) && return T(time)
    frequency = ins isa Annuity ? ins.frequency : 1
    i = searchsortedfirst(dates, time)
    for k in (i - 1, i)
        checkbounds(Bool, dates, k) || continue
        date = dates[k]
        distance = abs(time - date)
        tolerance = max(1.0e-9 / frequency, 4max(eps(float(time)), eps(float(date))))
        distance <= tolerance && distance < 0.5 / frequency && return T(date)
    end
    return T(time)
end
