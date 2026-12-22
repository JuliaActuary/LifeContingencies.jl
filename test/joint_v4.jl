module JointV4
using Test
import LifeContingencies as LC, LifeContingencies.Experimental as E, MortalityTables as MT, FinanceCore as FC

struct Curve
    reset::Int
end
FC.discount(c::Curve, t) = exp(-0.02 * (t - c.reset) - 0.003 * (t - c.reset)^2)
FC.discount(c::Curve, a, b) = FC.discount(c, b) / FC.discount(c, a)
const claim = E.TransitionPayment((i, s, d) -> s === :active && d === :dead ? 100000.0 : 0.0)
const due = E.StatePayment((t, s) -> t < 10 && s === :active ? -100.0 : 0.0)
const initial = [:active => 1.0]
const terms = (; claim, due)
const ordered = E.EndOfPeriod(:lapse)
const assumed = (lapse = E.AssumeAbsolute(),)
function compare(m, contract, curve, grid; start = initial)
    p = E.project(contract, m; grid, initial = start, history = true)
    v = E.present_values(contract, m, curve; grid, initial = start)
    b = E.policy_values(contract, m, curve; grid, terminal = 0, history = true)
    for k in keys(contract)
        @test sum(cf.amount * FC.discount(curve, first(grid), cf.time) for cf in p.cashflows[k]) ≈ v[k]
        @test sum(mass * b.before[s][k] for (s, mass) in start) ≈ v[k]
    end
    @test all(d -> sum(values(d)) ≈ 1, p.history)
    return p, v, b
end
@testset "Paired release policy" begin
    t = MT.table(1118)
    w = MT.table(1701)
    m = E.MultipleDecrement((death = t, lapse = w), ordered; issue_age = 40, years = 10, assume = assumed)
    p, v, b = compare(m, terms, 0.03, 0:10)
    # Fixed XML cells from 1118, issue 40, and 1701. This loop shares neither
    # coordinate lookup nor event composition with the production model.
    q = [0.0005, 0.00068, 0.00083, 0.00097, 0.00116, 0.00142, 0.00171, 0.00199, 0.00221, 0.00245]
    wref = [0.2, 0.12, 0.1, 0.088, 0.08, 0.072, 0.064, 0.058, 0.054, 0.05]
    mass = 1.0
    for k in 1:10
        @test p.cashflows.claim[k].amount ≈ mass * q[k] * 100000
        @test m.rows[k].exits.lapse ≈ (1 - q[k]) * wref[k]
        mass *= (1 - q[k]) * (1 - wref[k])
        @test p.history[k + 1][:active] ≈ mass
    end
    @test v.claim ≈ 615.6944550237265
    @test p.final[:active] ≈ 0.3855110407984348
    @test b.history[6][:active].before.claim ≈ 767.1532537219721
    @test m.rows[6].exits.death == 0.00142
    # Independent answers computed from XML. Reset only the curve, never the policy.
    for (reset, death, premium) in [
            (0, 697.1116044979027, -393.4601523539046),
            (5, 763.480286179485, -414.9912312504263),
        ]
        c = Curve(reset)
        _, tail, suffix = compare(m, terms, c, 5:10)
        @test tail.claim ≈ death
        @test tail.due ≈ premium
        terminal = (claim = s -> suffix.after[s].claim, due = s -> suffix.after[s].due)
        cut = E.policy_values(terms, m, c; grid = 0:5, terminal)
        _, whole, _ = compare(m, terms, c, 0:10)
        @test cut.before[:active].claim ≈ whole.claim
        @test cut.before[:active].due ≈ whole.due
    end
    compare(m, terms, Curve(0), 0:10; start = [:active => 0.8, :dead => 0.2])
    for grid in (0:0.5:1, 0:2:10, 10:11)
        @test_throws ArgumentError E.project(terms, m; grid, initial)
    end
    @test_throws ArgumentError E.MultipleDecrement((death = t, lapse = w), ordered; issue_age = 40, years = 1)
    @test_throws ArgumentError LC.SingleLife(w; issue_age = 40)
    @test_throws DomainError LC.SingleLife(MT.table(4); issue_age = 99, years = 1)
    life = LC.SingleLife(t; issue_age = 40, years = 10)
    @test life.info == MT.tableinfo(t)
    t.select[40][40] = 0.0
    @test life.mortality[40] == m.rows[1].exits.death == 0.0005
    @test LC.SingleLife(MT.table(352); issue_age = 70, allow_open_band = true).mortality[70] == 0.01137
    v = [0.1, 0.2]; l = LC.SingleLife(v); v[1] = 0.0
    @test MT.survival(l, 1) == 0.9
    @test_throws ArgumentError LC.SingleLife(Union{Missing, Vector{Float64}}[missing, [0.2]]; issue_age = 1)
    for q in (1.0f-8, 1.0e-20)
        x = LC.SingleLife([q])
        basis = LC.LifeContingency(x, zero(q))
        @test MT.decrement(x, 0, 1) == q
        @test LC.C(basis, 0) == q
        @test LC.present_value(LC.Insurance(basis, 1)) == q
    end
end

@testset "Row laws on production methods" begin
    q = (death = 1 // 10, lapse = 1 // 5)
    a, b = E.stage(q, :death), E.stage(q, :lapse)
    c = E.stage((death = 1 // 20, lapse = 0 // 1), :death)
    unit = E.Row(1 // 1, (death = 0 // 1, lapse = 0 // 1))
    @test E.compose(unit, a) == E.compose(a, unit) == a
    @test E.compose(E.compose(a, b), c) == E.compose(a, E.compose(b, c))
    @test E.compose(a, b).exits == (death = 1 // 10, lapse = 9 // 50)
    @test E.compose(b, a).exits == (death = 2 // 25, lapse = 1 // 5)
    @test_throws MethodError E.compose(a, E.Row(1 // 1, (death = 0 // 1,)))
    # a certain event takes every exit, which is the limit of the shares, whichever event it is
    for certain in (:death, :lapse), other in (0.0, 0.2, 0.999)
        rates(q) = certain === :death ? (death = q, lapse = other) : (death = other, lapse = q)
        row = E.combine(rates(1.0), E.ConstantForces())
        @test row == E.stage(rates(1.0), certain)
        @test row.stay == 0 && row.exits[certain] == 1 && sum(row.exits) == 1
        shares = [E.combine(rates(1 - e), E.ConstantForces()).exits[certain] for e in (1.0e-2, 1.0e-6, 1.0e-12)]
        @test issorted(shares) && shares[end] <= 1
    end
    @test_throws DomainError E.combine((death = 1.0, lapse = 1.0), E.ConstantForces())
    # with a lapse rate of 1, only a lapse at the anniversary keeps the deaths
    @test E.combine((death = 0.1, lapse = 1.0), E.EndOfPeriod(:lapse)).exits == (death = 0.1, lapse = 0.9)
    @test E.combine((death = 1.0e-20, lapse = 0.0), E.ConstantForces()).exits.death ≈ 1.0e-20
    death = MT.MortalityTable(MT.UltimateMortality([0.1, 0.1]; start_age = 40))
    lapse = MT.DecrementTable([0.2, 0.2]; event = :lapse, basis = MT.ProbabilityBasis.Absolute)
    m = E.MultipleDecrement((; death, lapse), ordered; issue_age = 40, years = 2)
    surrender = E.TransitionPayment((i, s, t) -> s == :active && t == :lapsed ? 50.0 : 0.0)
    premium = E.StatePayment((t, s) -> s == :active && t < 2 ? -100.0 : 0.0)
    certain = E.CertainPayment([0.5, 1.0, 2.0], [2.0, 3.0, 4.0])
    _, v, _ = compare(m, (; claim, surrender, premium, certain), 0.0, 0:2)
    @test v.claim ≈ 17200
    @test v.surrender ≈ 15.48
    @test v.premium ≈ -172
    @test v.certain ≈ 9
    single = LC.SingleLife(death; issue_age = 40)
    oneexit = E.MultipleDecrement((; death), E.EndOfPeriod(:death); issue_age = 40, years = 2)
    @test E.present_values((; claim), oneexit, 0.03; grid = 0:2, initial).claim ≈
        100000 * LC.present_value(LC.Insurance(single, 0.03, 2))
    benefit = LC.Insurance(single, Curve(0), 2)
    contract = LC.unit_payments(benefit).contract
    p, v, b = compare(single, contract, Curve(0), 0:(1 / 12):2; start = [:alive => 1.0])
    @test [cf.time for cf in p.cashflows.benefit] == [1, 2]
    @test [cf.amount for cf in p.cashflows.benefit] ≈ [0.1, 0.09]
    @test v.benefit ≈ LC.present_value(benefit)
end

@testset "Binding, schedule and horizon validation" begin
    a = LC.SingleLife([0.2, 1.0]; issue_year = 2020)
    b = LC.SingleLife([0.2, 1.0]; issue_year = 2021)
    @test_throws ArgumentError LC.JointLife((a, b), LC.LastSurvivor(), LC.Independent())
    @test_throws OverflowError LC.timepoints(LC.AnnuityDue(a, 0.03, typemax(Int); frequency = 12))
    d = E.MultipleDecrement((death = MT.table(1118),), E.EndOfPeriod(:death); issue_age = 40, years = 10)
    @test_throws ArgumentError E.project(terms, d; grid = 11:11, initial)
    @test_throws ArgumentError E.policy_values(terms, d, 0.03; grid = [0.5], terminal = 0)
    c = MT.cohort(MT.table(3534), MT.table(3612); age = 65, year = 2025)
    @test_throws ArgumentError LC.SingleLife(c; issue_age = 65, issue_year = 2026)
    l = LC.SingleLife(c; issue_age = 65, issue_year = 2025)
    @test LC.present_value(LC.Insurance(l, 0.0, 2)) ≈ MT.decrement(c.ultimate, 65, 67)
    @test LC.MortalityBasis(c; issue_age = 65).issue_year == 2025
    @test LC.SingleLife(c; issue_age = 66).issue_year == 2026
    @test LC.SingleLife(c; issue_age = 66).mortality == LC.SingleLife(c; issue_age = 66, issue_year = 2026).mortality
    d = E.MultipleDecrement((death = c,), E.EndOfPeriod(:death); issue_age = 66, years = 5)
    @test d.choices.issue_year == 2026
    basis = LC.MortalityBasis(c; issue_age = 66, issue_year = 2026)
    @test LC.SingleLife(basis).issue_year == 2026
    @test LC.SingleLife(basis; issue_year = 2026).mortality === basis.mortality
    @test_throws ArgumentError LC.SingleLife(basis; issue_year = 2025)
    @test_throws ArgumentError LC.SingleLife(basis; issue_year = nothing)
end
@testset "Decrements from a mortality basis" begin
    t = MT.table(1118)
    w = MT.DecrementTable([0.3 / k for k in 1:81]; event = :lapse, basis = MT.ProbabilityBasis.Absolute)
    # through the last rate of the table, which is 1
    for rule in (ordered, E.EndOfPeriod(:death), E.ConstantForces())
        a = E.MultipleDecrement((death = t, lapse = w), rule; issue_age = 40, years = 81)
        b = E.MultipleDecrement((death = LC.MortalityBasis(t; issue_age = 40), lapse = w), rule; years = 81)
        @test a.rows == b.rows && a.info == b.info && a.choices == b.choices
        final = E.project((;), a; grid = 0:81, initial).final
        @test get(final, :active, 0.0) == 0
        @test sum(values(final)) ≈ 1
    end
    # with constant forces, those who survive both events are the product of the two survivals
    m = E.MultipleDecrement((death = t, lapse = w), E.ConstantForces(); issue_age = 40, years = 81)
    q, l = MT.rates(t; issue_age = 40), MT.rates(w; issue_age = 40, years = 81)
    @test all(m.rows[k].stay ≈ (1 - q[39 + k]) * (1 - l[39 + k]) for k in 1:81)
    @test all(sum(m.rows[k].exits) ≈ 1 - m.rows[k].stay for k in 1:81)

    basis = LC.MortalityBasis(t; issue_age = 40, years = 10)
    death(b; kwargs...) = E.MultipleDecrement((; death = b), E.EndOfPeriod(:death); kwargs...)
    @test death(basis; years = 10, issue_age = 40).rows == death(t; years = 10, issue_age = 40).rows
    @test_throws "covers 10 policy years, not 11" death(basis; years = 11)
    @test_throws ArgumentError death(basis; years = 0)
    @test_throws "must match the mortality basis age 40" death(basis; years = 5, issue_age = 41)
    @test_throws "supply issue_age" death(t; years = 5)
    @test_throws ArgumentError E.MultipleDecrement((death = t, lapse = basis), ordered; issue_age = 40, years = 5)
    # a cohort basis fixes the year, an undated one accepts it
    dated = LC.MortalityBasis(MT.cohort(MT.table(3534), MT.table(3612); age = 65, year = 2025); issue_age = 66)
    @test death(dated; years = 5).choices.issue_year == 2026
    @test_throws ArgumentError death(dated; years = 5, issue_year = 2025)
    @test death(basis; years = 5, issue_year = 2025).choices.issue_year == 2025
end

@testset "Survival vector of a life" begin
    q = MT.UltimateMortality([0.1, 0.2, 1.0]; start_age = 60)
    a, b = LC.SingleLife(q), LC.SingleLife(q; issue_age = 61)
    @test MT.survival(a) isa Vector{Float64}
    @test MT.survival(a) ≈ [1, 0.9, 0.72, 0]
    @test MT.survival(a)[2] == MT.survival(a, 1)
    for contingency in (LC.LastSurvivor(), LC.FirstToDie())
        life = LC.JointLife(a, b; contingency)
        @test MT.survival(life) == [MT.survival(life, t) for t in 0:MT.omega(life)]
    end
    @test_throws DomainError MT.survival(LC.SingleLife(MT.Gompertz(a = 0.0002, b = 0.13); issue_age = 40))
end

@testset "One-line printing" begin
    t = MT.table(1118)
    table = "rates for ages 40:120 from SOA 1118 blocks 1, 2"
    life = LC.SingleLife(t; issue_age = 40)
    @test string(LC.MortalityBasis(t; issue_age = 40)) == "MortalityBasis(issue_age=40, $table)"
    @test string(life) == "SingleLife(issue_age=40, $table)"
    @test string(LC.SingleLife([0.1, 0.2]; alive = false, issue_year = 2025, fractional_assump = MT.Balducci())) ==
        "SingleLife(issue_age=1, issue_year=2025, alive=false, fractional_assump=$(MT.Balducci()), rates for ages 1:2)"
    @test occursin("Makeham", string(LC.SingleLife(MT.Gompertz(a = 0.0002, b = 0.13); issue_age = 40)))
    cohort = MT.cohort(MT.table(3534), MT.table(3612); age = 65, year = 2025)
    @test occursin("from SOA 3534 block 1, cohort aged 65 in 2025, improved from 2012", string(LC.SingleLife(cohort; issue_age = 65)))
    lc = LC.LifeContingency(life, 0.04)
    @test string(lc) == "LifeContingency($life, 0.04)"
    @test string(LC.Insurance(lc)) == "Insurance($life, 0.04)"
    @test string(LC.Endowment(lc, 10)) == "Endowment($life, 0.04, 10)"
    @test string(LC.AnnuityDue(lc)) == "AnnuityDue($life, 0.04)"
    @test string(LC.AnnuityImmediate(lc, 10; certain = 2, frequency = 12)) == "AnnuityImmediate($life, 0.04, 10; certain=2, frequency=12)"
    joint = LC.JointLife(life, life; contingency = LC.LastSurvivor())
    @test string(joint) == "JointLife($life, $life; contingency=$(LC.LastSurvivor()))"
    policy = LC.PricedPolicy(LC.Insurance(lc, 10), LC.AnnuityDue(lc, 10); premium = 0.01)
    @test string(policy) == "PricedPolicy(Insurance($life, 0.04, 10), AnnuityDue($life, 0.04, 10); premium=0.01)"
    m = E.MultipleDecrement((death = t, lapse = MT.table(1701)), ordered; issue_age = 40, years = 10, assume = assumed)
    @test startswith(string(m), "MultipleDecrement(issue_age=40, years=10, rule=")
    @test endswith(string(m), ", death from SOA 1118 blocks 1, 2, lapse from SOA 1701 block 1)")
    @test !any(x -> occursin('\n', repr("text/plain", x)), (life, joint, lc, policy, m))
end

@testset "Revaluing on a cohort" begin
    static, scale = MT.table(3534), MT.table(3612)
    cohort(age) = MT.cohort(static, scale; age, year = 2025)
    lc(life) = LC.LifeContingency(life, 0.04)
    price(life; kwargs...) = LC.PricedPolicy(LC.Insurance(lc(life)), LC.AnnuityDue(lc(life)); kwargs...)
    life(t; kwargs...) = LC.SingleLife(t; issue_age = 65, kwargs...)
    # the value at year 5 of a policy issued at 65 that is still in force, from the rates alone
    function expected(q, premium)
        alive, value = 1.0, 0.0
        for x in 70:lastindex(q)
            value -= alive * premium * 1.04^(70 - x)
            value += alive * q[x] * 1.04^(69 - x)
            alive *= 1 - q[x]
        end
        return value
    end
    policy = price(life(static))
    @test policy.benefit.life.issue_year === nothing
    revalued = LC.policy_value(policy, 5; basis = lc(life(cohort(65))))
    @test revalued ≈ expected(cohort(65).ultimate, policy.premium)
    @test revalued < LC.policy_value(policy, 5)
    # a policy that records its issue year has the same value, on a basis with or without one
    dated = price(life(static; issue_year = 2025))
    @test LC.policy_value(dated, 5; basis = lc(life(cohort(65)))) == revalued
    @test LC.policy_value(price(life(cohort(65)); premium = policy.premium), 5; basis = lc(life(static))) ≈
        LC.policy_value(policy, 5)
    # two different years contradict each other, and the error names them
    other = price(life(static; issue_year = 2024))
    @test_throws "issue year 2025, but the policy was issued in 2024" LC.policy_value(other, 5; basis = lc(life(cohort(65))))
    # the products of one policy still share one issue year
    @test_throws ArgumentError LC.PricedPolicy(LC.Insurance(lc(life(static))), LC.AnnuityDue(lc(life(static; issue_year = 2025))))
    # joint lives have one issue year, whichever life records it
    joint(a, b) = LC.JointLife(a, b; contingency = LC.LastSurvivor())
    second(t; kwargs...) = LC.SingleLife(t; issue_age = 60, kwargs...)
    both = lc(joint(life(cohort(65)), second(cohort(60))))
    @test LC.policy_value(price(joint(life(static), second(static))), 5; basis = both) ==
        LC.policy_value(price(joint(life(static; issue_year = 2025), second(static))), 5; basis = both)
    @test_throws "issue year 2025, but the policy was issued in 2024" LC.policy_value(
        price(joint(life(static), second(static; issue_year = 2024))), 5;
        basis = lc(joint(life(cohort(65)), second(static)))
    )
end
@testset "Reusable mortality basis" begin
    t = MT.table(1118)
    basis = LC.MortalityBasis(t; issue_age = 40, issue_year = 2025, years = 4)
    life = @inferred LC.SingleLife(basis)
    @test life.issue_age == 40
    @test life.issue_year == 2025
    @test LC.SingleLife(basis; issue_year = nothing).issue_year === nothing
    @test LC.SingleLife(basis; issue_year = Int32(2025)).issue_year === 2025
    other = LC.SingleLife(basis; issue_year = 2026, alive = false, fractional_assump = MT.ConstantForce())
    @test other.issue_year == 2026
    @test !other.alive && other.fractional_assump isa MT.ConstantForce
    @test life.basis === other.basis === basis
    @test life.info === basis.info
    @test all(k -> hasproperty(life, k), (:mortality, :info, :issue_age, :issue_year, :basis))
    @test all(k -> isconst(typeof(basis), k), fieldnames(typeof(basis)))
    @test (@inferred LC.survival(life, 2)) == MT.survival(basis.mortality, 40, 42)
    @test life.mortality === other.mortality === basis.mortality
    @test life.info == MT.tableinfo(t)
    @test_throws ArgumentError LC.SingleLife(basis; issue_year = 2025.0)

    fresh = LC.SingleLife(t; issue_age = 40, issue_year = 2025, years = 4)
    @test fresh.basis isa LC.MortalityBasis && fresh.basis !== basis
    @test fresh.mortality !== basis.mortality
    @test LC.SingleLife(fresh.basis).issue_year == 2025
    # A checked life holds a reference to its selection, even in an array of contracts.
    @test sizeof(life) < sizeof(basis.info)
    @test life.mortality == fresh.mortality
    @test firstindex(life.mortality) == 40 && lastindex(life.mortality) == 43
    @test collect(life.mortality) == t.select[40][40:43]
    ultimate = LC.MortalityBasis(t; issue_age = 40, years = 4, select = false)
    @test collect(LC.SingleLife(ultimate).mortality) == t.ultimate[40:43]
    @test LC.SingleLife(ultimate).issue_year === nothing

    benefit = LC.Insurance(life, 0.03, 4)
    policy = LC.PricedPolicy(benefit, LC.AnnuityDue(LC.SingleLife(basis), 0.03, 4))
    @test policy.benefit.life.basis === policy.premiums.life.basis === basis
    value = LC.policy_value(policy, 1)
    t.select[40][40] = 0.5
    @test LC.SingleLife(basis).mortality[40] == 0.0005
    @test LC.present_value(benefit) == LC.present_value(LC.Insurance(fresh, 0.03, 4))
    @test LC.policy_value(policy, 1; basis = LC.LifeContingency(LC.SingleLife(basis), 0.03)) == value

    @test_throws DomainError LC.MortalityBasis(MT.table(4); issue_age = 99, years = 1)
    incomplete = MT.MortalityTable(MT.UltimateMortality(Union{Missing, Float64}[missing, 1.0]))
    @test_throws DomainError LC.MortalityBasis(incomplete; issue_age = 0, years = 1)
    complete_row = LC.SingleLife(incomplete; issue_age = 1)
    @test eltype(complete_row.mortality) == Float64
    @test complete_row.basis.mortality[1] == 1.0
    grouped = MT.table(352)
    @test_throws ArgumentError LC.MortalityBasis(grouped; issue_age = 70)
    band = LC.MortalityBasis(grouped; issue_age = 70, allow_open_band = true)
    @test LC.SingleLife(band).mortality[70] == 0.01137

    for input in (t.select[40], MT.Gompertz(a=0.0002, b=0.13))
        direct = LC.SingleLife(input; issue_age=40)
        @test direct.basis === nothing && direct.info === nothing
        @test direct.issue_age == 40 && direct.mortality == input
        @test LC.survival(direct, 2) == MT.survival(input, 40, 42)
    end
end
@testset "Exact binding and grid-date pricing" begin
    t = MT.table(1118)
    alloc(t) = @allocated LC.SingleLife(t; issue_age = 40)
    alloc(t)
    @test alloc(t) < 8192
    l = LC.SingleLife(t; issue_age = 40)
    @test l.mortality == t.select[40] && l.mortality !== t.select[40]
    @test_throws ArgumentError LC.SingleLife(MT.table(950); issue_age = 25)
    @test_throws ArgumentError LC.SingleLife(MT.table(3710)[1]; issue_age = 40)
    for (a, b) in ((0.0, 1 / 12), (0.5, 1.0), (0.8, 1.2))
        row = E.transitions(l, E.Interval(a, b), :alive)
        @test last(first(row)) ≈ MT.survival(l, a, b)
        @test last(last(row)) ≈ MT.decrement(l.mortality, 40 + a, 40 + b, MT.UniformDeaths())
    end
    ann = E.StatePayment((t, s) -> s === :alive ? 1.0 : 0.0)
    immediate = E.TransitionPayment((i, s, d) -> s === :alive && d === :dead ? 1.0 : 0.0)
    delayed = E.TransitionPayment(immediate.f; settle = ceil)
    for contract in ((; ann), (; ann, immediate), (; ann, immediate, delayed))
        compare(l, contract, Curve(0), 0:(1 / 12):2; start = [:alive => 1.0])
    end
end
end
