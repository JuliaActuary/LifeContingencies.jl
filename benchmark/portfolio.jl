# Include in an environment with BenchmarkTools, LifeContingencies 4 and MortalityTables 4.
module PortfolioBenchmark

using BenchmarkTools
using LifeContingencies
import MortalityTables as MT

function bind_each(table, policies)
    return [Insurance(SingleLife(table; issue_age=p.age, issue_year=p.year, years=20), 0.04, 20)
            for p in policies]
end

function share_by_age(table, policies)
    bases = Dict(age => MortalityBasis(table; issue_age=age, years=20)
                 for age in unique(p.age for p in policies))
    return [Insurance(SingleLife(bases[p.age]; issue_year=p.year), 0.04, 20)
            for p in policies]
end

function report(name, build, table, policies)
    contracts = build(table, policies)
    trial = median(@benchmark $build($table, $policies) seconds=2)
    println(name, " | ", round(trial.time / 1e6; digits=3), " ms | ",
            trial.memory, " B allocated | ", trial.allocs, " allocations | ",
            Base.summarysize(contracts), " B retained")
    return contracts
end

function run_portfolio(n=10_000)
    table = MT.table(1118)
    policies = [(age=20 + i % 61, year=2020 + i % 5) for i in 0:(n - 1)]
    println("Julia ", VERSION, " | ", n, " policies | SOA 1118 | 20-year term")
    direct = report("Bind per policy", bind_each, table, policies)
    shared = report("Share by age", share_by_age, table, policies)
    bases = Dict(c.life.issue_age => c.life.basis for c in shared)
    @assert all(c -> c.life.basis === bases[c.life.issue_age], shared)
    @assert all(zip(direct, shared)) do (a, b)
        a.life.issue_year == b.life.issue_year && present_value(a) == present_value(b)
    end
    return nothing
end

run_portfolio()
end
