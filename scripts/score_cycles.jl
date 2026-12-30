# One command for many duty cycles: free-running predictions, peaks, margins and verdicts.
#   score_cycles.jl {tnn|simple} PARAMS.csv CONDITIONS.csv INPUT_DIR OUT_DIR ID...
# CONDITIONS.csv must describe the same cycles that PARAMS.csv was fitted to.
# INPUT_DIR holds profile_<id>.parquet, written by prepare_data.jl. OUT_DIR gets one curve file per cycle,
# verdicts.csv with one row per requested cycle (failed ones too), and inputs.toml.
# The 54 test cycles of assets/data/split.json are refused unless SCORE_TEST=yes, and never
# overwritten, so that nobody tunes a model on them by accident.
include("common.jl")
using DyadInterface: symbolic_container
using SciMLBase: successful_retcode
using Statistics, Printf, TOML, SHA
const M = MotorTemperatureSciMLDemo
kind, params, conds, indir, outdir = ARGS[1:5]; ids = parse.(Int, ARGS[6:end])
const SPLIT = read(joinpath(DATA_DIR, "split.json"), String)
group(k) = parse.(Int, split(match(Regex("\"$k\":\\s*\\[([^\\]]*)\\]"), SPLIT)[1], ","))
if !isempty(intersect(ids, group("test")))
    get(ENV, "SCORE_TEST", "") == "yes" || error("test cycles are locked")
    isfile(joinpath(outdir, "verdicts.csv")) && error("the final score exists already: $outdir")
end
kind in ("tnn", "simple") || error("unknown model $kind")
M.check_fit_matches_conditions(params, conds)
mkpath(outdir)
conditions = CSV.read(conds, DataFrame)
rule = PartialDutyCycleCheckAnalysisSpec(; model = nothing, calibration = params, conditions = conds)  # the analysis defaults
open(joinpath(outdir, "inputs.toml"), "w") do io
    TOML.print(io, Dict("model" => kind, "parameters" => params, "parameters_sha256" => bytes2hex(open(sha256, params)),
        "conditions" => conds, "conditions_sha256" => bytes2hex(open(sha256, conds)),
        "rule" => Dict(string(f) => getfield(rule, f) for f in (:winding_limit, :magnet_limit, :winding_allowance, :magnet_allowance, :max_outside))))
end
x = Float64.(CSV.read(params, DataFrame).value)
function setup(id)
    f = abspath(joinpath(indir, "profile_$id.parquet"))
    T = M.Models.Tests
    kind == "tnn" && (h = T.TestTNNProfile(; name = :TestTNNProfile, data_file = f); return symbolic_container(T.TestTNNProfileAnalysis(; model = h, stop = 1.0)))
    h = T.TestSimpleProfile(; name = :TestSimpleProfile, data_file = f)
    symbolic_container(T.TestSimpleProfileTransient(; model = h, stop = 1.0))
end
function score(id)
    sys = setup(id); (; t, meas) = profile_data(sys)
    ex = build_experiment(sys; name = "profile_$id"); ip = build_invprob(ex, build_search_space(sys))
    n = length(search_space_names(ip))
    wall = @elapsed sol = simulate(ex, ip, x[1:n]; tspan = (0.0, t[end]), saveat = t)
    successful_retcode(sol) || error("solver: $(sol.retcode)")
    P = reduce(vcat, [permutedims(sol(t; idxs = s).u .* MAX_TEMP) for s in temperature_states(sys)])
    raw = read_parquet(joinpath(indir, "profile_$id.parquet"))
    out = outside_share(raw.torque, raw.motor_speed, conditions)
    v = verdict_table(P, meas, out, rule)
    # Peaks and errors use every sample. The saved curves have one sample in ten.
    keep = 1:10:length(t); d = DataFrame(time = t[keep])
    for (i, c) in enumerate(TARGET_COLS); d[!, "$(c)_pred"] = P[i, keep]; d[!, "$(c)_meas"] = meas[i, keep]; end
    CSV.write(joinpath(outdir, "cycle_$id.csv"), d)
    err(i) = sqrt(mean(abs2, P[i, :] .- meas[i, :]))
    return (; cycle = id, status = "ok", winding_peak_C = maximum(P[4, :]), magnet_peak_C = maximum(P[1, :]), outside_pct = out,
        verdict = v.verdict[3], measured_winding_C = maximum(meas[4, :]), measured_magnet_C = maximum(meas[1, :]),
        winding_rms_C = err(4), magnet_rms_C = err(1), solve_s = wall)
end
rows = map(ids) do id
    try
        r = score(id); @printf("cycle %d  winding %.1f  magnet %.1f  %s\n", id, r.winding_peak_C, r.magnet_peak_C, r.verdict); flush(stdout); r
    catch e
        println("cycle $id FAILED ", sprint(showerror, e)); flush(stdout)
        (; cycle = id, status = "failed", winding_peak_C = NaN, magnet_peak_C = NaN, outside_pct = NaN, verdict = "failed",
            measured_winding_C = NaN, measured_magnet_C = NaN, winding_rms_C = Inf, magnet_rms_C = Inf, solve_s = NaN)
    end
end
CSV.write(joinpath(outdir, "verdicts.csv"), DataFrame(rows))
