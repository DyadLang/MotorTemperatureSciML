# Fit the simple thermal network on profile 79 only, over the same 4 h window as the
# neural one. Start number is the first argument; best training error wins.
include("common.jl")
using DyadInterface: symbolic_container
using SciMLBase: successful_retcode
using ADTypes, ForwardDiff, Random, Statistics
const START = parse(Int, ARGS[1]); const OUT = joinpath(RUNS_DIR, "fit79_simple"); mkpath(OUT)
const M = MotorTemperatureSciMLDemo
h = M.Models.Tests.TestSimpleProfile(; name = :TestSimpleProfile, data_file = profile_uri(79))
sys = symbolic_container(M.Models.Tests.TestSimpleProfileTransient(; model = h, stop = 1.0))
ex = build_experiment(sys; tspan = (0.0, 14400.0), name = "profile_79_simple")
rng = Xoshiro(START); j(n) = START == 1 ? zeros(n) : 1.2 .* randn(rng, n)
b(x0, lo, hi) = (clamp.(x0, lo + 0.1, hi - 0.1), fill(lo, length(x0)), fill(hi, length(x0)))
sp = [sys.model.conductances.g => b(fill(-2.5, 14) .+ j(14), -12.0, 3.0),
      sys.model.conductances.g_speed => b(fill(-3.0, 5) .+ j(5), -12.0, 3.0),
      sys.model.losses.k => b([-5.0, -5, -5, -5, -4, -4, -2, -3] .+ j(8), -12.0, 3.0),
      sys.model.cap_block.caps => b(fill(-5.0, 4) .+ 0.4 .* j(4), -12.0, 1.0)]
ip = build_invprob(ex, sp)
t0 = time(); n = Ref(0)
cb = (s, l) -> (n[] += 1; n[] % 20 == 1 && (println("start $START iter $(n[]) loss $l  $(round(time()-t0)) s"); flush(stdout)); false)
r = calibrate(ip, SingleShooting(; maxiters = 600, maxtime = parse(Float64, get(ENV, "FIT_MAXTIME", "1500")), callback = cb); adtype = AutoForwardDiff())
x = collect(r.u); (; t) = profile_data(sys)
(; meas) = profile_data(sys); tt = 0.0:10.0:14400.0
sol = simulate(ex, ip, x; tspan = (0.0, 14400.0), saveat = tt)
idx = [searchsortedfirst(t, q) for q in tt]
rmsC = [sqrt(mean(abs2, sol(collect(tt); idxs = temperature_states(sys)[i]).u .* 200 .- meas[i, idx])) for i in 1:4]
CSV.write(joinpath(OUT, "start_$START.csv"), DataFrame(name = string.(search_space_names(ip)), value = x))
open(joinpath(OUT, "start_$START.toml"), "w") do io
    println(io, "start = $START\nretcode = \"$(r.retcode)\"\nobjective = $(r.original.objective)\nelapsed_s = $(r.elapsed)\ntrain_rms_C = $rmsC")
end
println("start $START done: ", r.retcode, " obj=", r.original.objective, " RMS [magnet yoke tooth winding] = ", round.(rmsC; digits = 2))
