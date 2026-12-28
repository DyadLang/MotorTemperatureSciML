# Fit the thermal neural network on profile 79 only (assets/data/split.json, "fit").
# Same method as train_stochastic_ms.jl, over a 4 h horizon (192 x 75 s segments).
# Saves a checkpoint every 10 epochs, and always saves the final state with its status.
include("common.jl")
using SciMLBase: successful_retcode
using DyadModelOptimizer: compute_residual, calibration_parameters
using Base.Threads: nthreads
using ADTypes, ForwardDiff, Dates
const PID = 79; const HORIZON = 14400.0; const NSEG = 192; const SPE = NSEG ÷ BATCH_SIZE
const INNER = parse(Int, get(ENV, "FIT_INNER", "50")); const OUTER = parse(Int, get(ENV, "FIT_OUTER", "10"))
const OUT = joinpath(RUNS_DIR, "fit79"); mkpath(OUT)

sys = build_system(PID)
experiment = build_experiment(sys; tspan = (0.0, HORIZON), name = "profile_$PID")
invprob = build_invprob(experiment, build_search_space(sys))
names_ = string.(search_space_names(invprob)); np = length(names_)
steps = Ref(0); t0 = time()
save_state(file, u) = CSV.write(joinpath(OUT, file), DataFrame(name = names_, value = collect(u)[1:np]))
open(joinpath(OUT, "loss.csv"), "w") do io; println(io, "step,elapsed_s,loss"); end
function cb(state, loss)
    steps[] += 1
    if steps[] % SPE == 0
        open(joinpath(OUT, "loss.csv"), "a") do io; println(io, steps[], ",", round(time() - t0; digits = 1), ",", loss); end
        ep = steps[] ÷ SPE
        ep % 10 == 0 && (save_state("checkpoint.csv", state.u); @info "epoch $ep" loss elapsed_min = round((time() - t0) / 60; digits = 1); flush(stderr))
    end
    return false
end
alg = make_sms(; n_segments = NSEG, batch_size = BATCH_SIZE, block_size = BLOCK_SIZE, learning_rate = 1e-3,
    inner_epochs = INNER, outer_maxiters = OUTER, continuity_tol = CONTINUITY_TOL_C, inner_kwargs = (; callback = cb))
@info "Fitting" started = now() np NSEG INNER OUTER max_steps = INNER * OUTER * SPE threads = nthreads(); flush(stderr)
calres = calibrate(invprob, alg; adtype = AutoForwardDiff())
g = zeros(4 * (NSEG - 1)); compute_residual(alg)(g, collect(calres.original.u), calibration_parameters(alg, invprob))
gap = maximum(abs, g) * MAX_TEMP
save_calibration(joinpath(OUT, "calibrated_params.csv"), calres, invprob)
open(joinpath(OUT, "status.toml"), "w") do io
    println(io, "retcode = \"$(calres.retcode)\"\nconverged = $(successful_retcode(calres.retcode) && gap < CONTINUITY_TOL_C)\nmax_gap_C = $gap\nsteps = $(steps[])\nelapsed_s = $(calres.elapsed)\nthreads = $(nthreads())\nfinished = \"$(now())\"")
end
@info "Done" calres.retcode gap steps[] calres.elapsed
