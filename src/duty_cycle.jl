# PartialDutyCycleCheckAnalysis: run a calibrated thermal network over one duty cycle and
# compare its peak winding and magnet temperatures with their limits.
# `scripts/score_cycles.jl` uses the same functions for many cycles.
using SHA: sha256
using TOML: TOML

"Torque and speed cell, and sampling, used to describe the fitted conditions."
const CONDITION_CELL = (; torque = 25.0, speed = 600.0)   # Nm, rpm
const CONDITION_STEP = 20      # one sample in 20 (10 s for the 2 Hz data)
const CONDITION_DWELL = 60.0   # s; a cell counts as fitted from this total time

"Torque and speed cell of each sample, `(round(|torque|/25 Nm), round(|speed|/600 rpm))`."
condition_cells(torque, speed; cell = CONDITION_CELL) =
    [(round(Int, abs(a) / cell.torque), round(Int, abs(n) / cell.speed)) for (a, n) in zip(torque, speed)]

"""
    fitted_conditions(profiles) -> DataFrame

Time [s] that the fitted cycles spent in each torque and speed cell. Each profile
has the columns `time`, `torque` and `motor_speed`.
"""
function fitted_conditions(profiles)
    seconds = Dict{Tuple{Int, Int}, Float64}()
    for p in profiles
        k = 1:CONDITION_STEP:length(p.time)
        dt = CONDITION_STEP * (p.time[2] - p.time[1])
        for c in condition_cells(p.torque[k], p.motor_speed[k])
            seconds[c] = get(seconds, c, 0.0) + dt
        end
    end
    cells = sort!(collect(keys(seconds)))
    return DataFrame(torque_cell = first.(cells), speed_cell = last.(cells), seconds = [seconds[c] for c in cells])
end

"Share of the time [%] in cells where the fitted cycles spent less than `CONDITION_DWELL`."
function outside_share(torque, speed, conditions)
    fitted = Set((r.torque_cell, r.speed_cell) for r in eachrow(conditions) if r.seconds >= CONDITION_DWELL)
    k = 1:CONDITION_STEP:length(torque)
    return 100 * mean(!in(fitted), condition_cells(torque[k], speed[k]))
end

"`within limits` or `too hot` only if the peak is farther from the limit than the allowance."
margin_verdict(peak, limit, allowance) =
    peak + allowance < limit ? "within limits" : peak - allowance > limit ? "too hot" : "bench test"

"""
    cycle_verdict(winding, magnet, outside, max_outside)

Verdict for the whole cycle. Outside the fitted conditions the answer is always a
bench test. If one temperature is too hot, the cycle is too hot; both must be within limits.
"""
function cycle_verdict(winding, magnet, outside, max_outside)
    outside > max_outside && return "bench test"
    "too hot" in (winding, magnet) && return "too hot"
    return winding == magnet == "within limits" ? "within limits" : "bench test"
end

"""
    check_fit_matches_conditions(fit_path, conditions_path)

Stop if the fit and the conditions file belong to different measured cycles: the
verdict would use the wrong fitted conditions. `assets/data/fits.toml` lists both.
"""
function check_fit_matches_conditions(fit_path, conditions_path)
    known = TOML.parsefile(joinpath(@__DIR__, "..", "assets", "data", "fits.toml"))
    key(path) = bytes2hex(open(sha256, path))
    fit, cond = get(known["fits"], key(fit_path), nothing), get(known["conditions"], key(conditions_path), nothing)
    if isnothing(fit) || isnothing(cond)
        @warn "The fit or the conditions file is not listed in assets/data/fits.toml. Make sure that both belong to the same measured cycles." fit_path conditions_path
    elseif fit != cond
        error("The fit used cycles $fit, but the conditions file describes cycles $cond. Use the conditions file of the same cycles.")
    end
end

abstract type AbstractPartialDutyCycleCheckAnalysisSpec <: AbstractAnalysisSpec end

"""
    PartialDutyCycleCheckAnalysis(; model, calibration, conditions, ...)

Free-running prediction of one duty cycle, with a verdict against the temperature
limits. See `dyad/PartialDutyCycleCheckAnalysis.dyad` for the parameters.
"""
@kwdef struct PartialDutyCycleCheckAnalysisSpec{M} <: AbstractPartialDutyCycleCheckAnalysisSpec
    name::Symbol = :PartialDutyCycleCheckAnalysis
    model::M
    overrides::Dict{SymbolicT, SymbolicT} = Dict{SymbolicT, SymbolicT}()
    __system::Union{Nothing, System} = nothing
    calibration::String
    conditions::String
    winding_limit::Float64 = 120.0
    magnet_limit::Float64 = 90.0
    winding_allowance::Float64 = 8.0
    magnet_allowance::Float64 = 5.0
    max_outside::Float64 = 5.0
    abstol::Float64 = 1e-6
    reltol::Float64 = 1e-6
end

struct DutyCycleCheckAnalysisSolution{SP, R} <: AbstractAnalysisSolution
    spec::SP
    run::R            # TNNFreeRunAnalysisSolution
    outside::Float64  # %
end

function DyadInterface.run_analysis(spec::PartialDutyCycleCheckAnalysisSpec)
    check_fit_matches_conditions(resolve_story_path(spec.calibration), resolve_story_path(spec.conditions))
    run = DyadInterface.run_analysis(TNNFreeRunAnalysisSpec(; spec.model, spec.overrides,
        spec.calibration, train_horizon = 0.0, spec.abstol, spec.reltol))
    inputs = stack(ModelingToolkit.getdefault(run.sys.interp_inputs.interpolator).u)
    conditions = CSV.read(resolve_story_path(spec.conditions), DataFrame)
    # Input channels 8 and 4 of TestTNNProfile: torque [Nm] and motor speed [rpm].
    return DutyCycleCheckAnalysisSolution(spec, run, outside_share(inputs[8, :], inputs[4, :], conditions))
end

PartialDutyCycleCheckAnalysis(; kwargs...) = run_analysis(PartialDutyCycleCheckAnalysisSpec(; kwargs...))
DyadInterface.symbolic_container(sol::DutyCycleCheckAnalysisSolution) = sol.run.sys

"One row for the winding, one for the magnet, one for the whole cycle."
function verdict_table(predicted, measured, outside, spec)
    peak(x, i) = maximum(@view x[i, :])
    pw, pm = peak(predicted, 4), peak(predicted, 1)
    vw = margin_verdict(pw, spec.winding_limit, spec.winding_allowance)
    vm = margin_verdict(pm, spec.magnet_limit, spec.magnet_allowance)
    r(x) = round(x; digits = 1)
    return DataFrame(
        item = ["Winding", "Magnet", "Whole cycle"],
        predicted_peak_C = [r(pw), r(pm), missing],
        limit_C = [spec.winding_limit, spec.magnet_limit, missing],
        margin_C = [r(spec.winding_limit - pw), r(spec.magnet_limit - pm), missing],
        allowance_C = [spec.winding_allowance, spec.magnet_allowance, missing],
        outside_fitted_conditions_pct = [missing, missing, r(outside)],
        verdict = [vw, vm, cycle_verdict(vw, vm, outside, spec.max_outside)],
        measured_peak_C = [r(peak(measured, 4)), r(peak(measured, 1)), missing],
        rms_error_C = [r(rms(predicted[i, :] .- measured[i, :])) for i in (4, 1)] |> x -> [x; missing])
end
verdict_table(sol::DutyCycleCheckAnalysisSolution) =
    verdict_table(sol.run.predicted, sol.run.measured, sol.outside, sol.spec)

function DyadInterface.AnalysisSolutionMetadata(::DutyCycleCheckAnalysisSolution)
    AnalysisSolutionMetadata([
        ArtifactMetadata(:SimulationSolutionPlot, ArtifactType.PlotlyPlot, "Winding and magnet temperature",
            "Predicted and measured temperature, with the limit."),
        ArtifactMetadata(:VerdictTable, ArtifactType.DataFrame, "Verdict table",
            "Predicted peak, limit, margin, share of time outside the fitted conditions, and verdict."),
        ArtifactMetadata(:SimulationSolutionTable, ArtifactType.DataFrame, "Prediction table",
            "Time, measured and predicted temperatures [°C]."),
        ArtifactMetadata(:RawSolution, ArtifactType.Native, "Raw ODE solution", "The free-running ODE solution."),
        ArtifactMetadata(:SimplifiedSystem, ArtifactType.Native, "Simplified system", "The structurally simplified model."),
    ], Symbol[])
end

function DyadInterface.artifacts(sol::DutyCycleCheckAnalysisSolution, name::Symbol)
    name == :SimulationSolutionPlot && return duty_cycle_figure(sol)
    name == :VerdictTable && return verdict_table(sol)
    name == :SimulationSolutionTable && return prediction_table(sol.run)
    name == :RawSolution && return sol.run.sol
    name == :SimplifiedSystem && return sol.run.sys
    error("Artifact $name not recognized for PartialDutyCycleCheckAnalysis")
end
DyadInterface.customizable_visualization(::DutyCycleCheckAnalysisSolution, ::PlotlyVisualizationSpec) = missing

Base.show(io::IO, sol::DutyCycleCheckAnalysisSolution) =
    print(io, "DutyCycleCheckAnalysisSolution (", last(verdict_table(sol).verdict), ")")
function Base.show(io::IO, ::MIME"text/plain", sol::DutyCycleCheckAnalysisSolution)
    show(io, sol); println(io); show(io, MIME"text/plain"(), verdict_table(sol))
end

export PartialDutyCycleCheckAnalysis, PartialDutyCycleCheckAnalysisSpec, AbstractPartialDutyCycleCheckAnalysisSpec,
       DutyCycleCheckAnalysisSolution, verdict_table, fitted_conditions, outside_share
