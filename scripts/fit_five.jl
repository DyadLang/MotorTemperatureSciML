# Fit one thermal block on five whole cycles (79 + the four reserve cycles) at once.
#   fit_five.jl {tnn|simple} START.csv NAME
# Both blocks get the same data, the same error measure and the same solver. Each cycle
# counts equally. START.csv is that block's own one-cycle fit. See docs/duty-cycle-check.md
# for the commands and settings of the shipped fits.
include("common.jl")
using DyadInterface: symbolic_container
using OrdinaryDiffEqTsit5: Tsit5
using ADTypes, ForwardDiff, Printf, Dates
const M = MotorTemperatureSciMLDemo
kind, start, name = ARGS; const OUT = joinpath(RUNS_DIR, "fit5"); mkpath(OUT)
const PROFILE_DIR = get(ENV, "PROFILE_DIR", joinpath(RUNS_DIR, "profiles"))   # written by prepare_data.jl
const CYCLES = parse.(Int, split(get(ENV, "FIT_CYCLES", "79,20,27,65,75"), ",")); const STRIDE = 10   # compare every 5 s
function setup(id)
    f = abspath(joinpath(PROFILE_DIR, "profile_$id.parquet")); T = M.Models.Tests
    kind == "tnn" && return symbolic_container(T.TestTNNProfileAnalysis(; model = T.TestTNNProfile(; name = :TestTNNProfile, data_file = f), stop = 1.0))
    return symbolic_container(T.TestSimpleProfileTransient(; model = T.TestSimpleProfile(; name = :TestSimpleProfile, data_file = f), stop = 1.0))
end
function experiment(id)
    sys = setup(id); (; t, meas) = profile_data(sys); k = 1:STRIDE:length(t)
    data = M.normalized_targets(t[k], meas[:, k])
    ex = Experiment(data, sys; tspan = (0.0, t[k[end]]), alg = Tsit5(), abstol = 1e-6, reltol = 1e-6, name = "profile_$id",
        depvars = M.temperature_depvars(sys), loss = meansquaredl2loss,
        overrides = [sys.model.thermal.T_init[i] => meas[i, 1] / MAX_TEMP for i in 1:4],
        prob_kwargs = (; fully_determined = true, optimize = :aggressive))
    return sys, ex
end
pairs_ = [experiment(id) for id in CYCLES]; sys = pairs_[1][1]; exs = [p[2] for p in pairs_]
x0 = Float64.(CSV.read(start, DataFrame).value)
function space(sys, x0)
    vars = kind == "tnn" ? [sys.model.cond_net.nn.p, sys.model.ploss_net.nn.p, sys.model.cap_block.caps] :
           [sys.model.conductances.g, sys.model.conductances.g_speed, sys.model.losses.k, sys.model.cap_block.caps]
    lo, hi = kind == "tnn" ? (-20.0, 20.0) : (-12.0, 3.0); n = 0; out = Pair[]
    for v in vars
        m = length(v); g = clamp.(x0[n+1:n+m], lo + 0.01, hi - 0.01); n += m
        push!(out, v => (g, fill(lo, m), fill(hi, m)))
    end
    return out
end
ip = JointInverseProblem(exs, space(sys, x0)); names_ = string.(search_space_names(ip)); np = length(names_)
# Check that the shared values reach every cycle: the joint error must equal the separate ones added up.
alg0 = SingleShooting(; maxiters = 1); xs = x0[1:np]
joint = objective(ip, alg0)(xs, DyadModelOptimizer.calibration_parameters(alg0, ip))
apart = [(q = InverseProblem(e, space(s, x0)); objective(q, alg0)(xs, DyadModelOptimizer.calibration_parameters(alg0, q))) for (s, e) in pairs_]
println("start error by cycle [C rms]: ", round.(sqrt.(apart) .* MAX_TEMP; digits = 2)); println("joint $joint  sum $(sum(apart))")
isapprox(joint, sum(apart); rtol = 1e-4) || error("joint error does not match the separate cycles")
flush(stdout)
vals(u) = hasproperty(u, :values) ? collect(u.values) : collect(u)   # the solver passes its own vector type
save_state(f, u) = CSV.write(joinpath(OUT, f), DataFrame(name = names_, value = vals(u)[1:np]))
t0 = time(); n = Ref(0); best = Ref(Inf)
open(io -> println(io, "iter,elapsed_s,loss"), joinpath(OUT, "$(name)_loss.csv"), "w")
cb = (s, l) -> begin
    n[] += 1; open(io -> println(io, "$(n[]),$(round(time() - t0; digits = 1)),$l"), joinpath(OUT, "$(name)_loss.csv"), "a")
    l < best[] && (best[] = l; save_state("$(name)_best.csv", s.u))
    n[] % 25 == 1 && (@printf("iter %d  mean rms %.3f C  %.0f s\n", n[], sqrt(l / length(exs)) * MAX_TEMP, time() - t0); flush(stdout)); false
end
# Gradient of Dyad's own error function, split over (cycle, block of values) across threads.
const NC = 12
singles = [InverseProblem(e, space(s, x0)) for (s, e) in pairs_]
costs = [(objective(q, alg0), DyadModelOptimizer.calibration_parameters(alg0, q)) for q in singles]
jobs = [(c, i) for c in eachindex(costs) for i in 1:NC:np]
struct FitTag end
function part(c, i, u)
    f, p = costs[c]; D = ForwardDiff.Dual{FitTag, Float64, NC}
    xd = [D(u[j], ForwardDiff.Partials(ntuple(q -> Float64(j == i + q - 1), NC))) for j in 1:np]
    return f(xd, p)
end
cached_u = fill(NaN, np); cached_g = zeros(np); cached_f = Ref(NaN)
function both!(u)
    u == cached_u && return nothing
    out = Vector{Any}(undef, length(jobs)); next = Threads.Atomic{Int}(1)
    Threads.@sync for _ in 1:Threads.nthreads()
        Threads.@spawn while true
            k = Threads.atomic_add!(next, 1); k > length(jobs) && break
            out[k] = part(jobs[k]..., u)
        end
    end
    fill!(cached_g, 0.0); f = 0.0
    for (k, (c, i)) in enumerate(jobs)
        i == 1 && (f += ForwardDiff.value(out[k]))
        for q in 1:min(NC, np - i + 1); cached_g[i+q-1] += ForwardDiff.partials(out[k], q); end
    end
    copyto!(cached_u, u); cached_f[] = f
    return nothing
end
fval(u, _) = sum(c[1](u, c[2]) for c in costs)
grad!(g, u, _) = (both!(collect(Float64, u)); copyto!(g, cached_g); nothing)
let u = collect(Float64, clamp.(xs, -19.9, 19.9))
    both!(u); st = @timed (fill!(cached_u, NaN); both!(u)); scale = maximum(abs, cached_g)
    # 1. Threading: the same blocks computed one at a time must agree to rounding error.
    worst = 0.0
    for (c, i) in jobs[unique(round.(Int, range(1, length(jobs), 8)))]
        d1 = part(c, i, u); d2 = fetch.([Threads.@spawn(part(c, i, u)) for _ in 1:4])
        worst = max(worst, maximum(maximum(abs.(ForwardDiff.partials(d) .- ForwardDiff.partials(d1))) for d in d2))
    end
    # 2. Value: against one-at-a-time derivatives. The ODE solver picks its steps from the values and
    #    their derivatives together, so these agree only to solver tolerance, judged against the largest entry.
    js = unique(round.(Int, range(1, np, 6)))
    ref = [ForwardDiff.derivative(h -> fval([k == j ? u[k] + h : u[k] + zero(h) for k in 1:np], nothing), 0.0) for j in js]
    dev = maximum(abs.(cached_g[js] .- ref)) / scale
    println("gradient check: serial vs parallel $worst; vs one-at-a-time $(round(100dev; digits = 3))% of the largest entry $scale; ",
        "$(round(st.time; digits = 1)) s per gradient on $(Threads.nthreads()) threads, $(round(100st.gctime / st.time))% memory cleanup, $(round(st.bytes / 1e9; digits = 1)) GB")
    worst <= 1e-12 * max(scale, 1) && dev < 0.01 || error("gradient check failed"); flush(stdout)
end
# The same solver and settings that SingleShooting uses by default.
using SciMLBase
lb, ub = kind == "tnn" ? (-20.0, 20.0) : (-12.0, 3.0)
prob = SciMLBase.OptimizationProblem(SciMLBase.OptimizationFunction(fval; grad = grad!), clamp.(xs, lb + 0.01, ub - 0.01); lb = fill(lb, np), ub = fill(ub, np))
r = SciMLBase.solve(prob, SingleShooting(; maxiters = 1).optimizer; maxiters = parse(Int, get(ENV, "FIT_MAXITERS", "3000")),
    maxtime = parse(Float64, get(ENV, "FIT_MAXTIME", "60")), callback = cb)
open(joinpath(OUT, "$name.toml"), "w") do io
    println(io, "kind = \"$kind\"\ncycles = $CYCLES\nretcode = \"$(r.retcode)\"\niterations = $(n[])\nbest_loss = $(best[])\nmean_rms_C = $(sqrt(best[] / length(exs)) * MAX_TEMP)\nelapsed_s = $(time() - t0)\nfinished = \"$(now())\"")
end
println("done: ", r.retcode, " iters ", n[], " mean rms ", sqrt(best[] / length(exs)) * MAX_TEMP)
