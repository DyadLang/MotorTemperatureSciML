# Runs the live analyses and saves their tables, curves and figures in runs/live/.
using MotorTemperatureSciMLDemo, CSV, CairoMakie
using DyadInterface: artifacts
const D = MotorTemperatureSciMLDemo.DutyCycles
out = joinpath(@__DIR__, "..", "runs", "live"); mkpath(out)
const FIVE = (; calibration = "dyad://MotorTemperatureSciMLDemo/data/fit_five_cycles.csv",
                conditions = "dyad://MotorTemperatureSciMLDemo/data/conditions_five_cycles.csv")
for (name, f) in ("cycle71_five_fits" => D.Cycle71FiveFits, "cycle36_one_fit" => D.Cycle36OneFit,
                  "cycle36_five_fits" => D.Cycle36FiveFits, "cycle2_five_fits" => D.Cycle2FiveFits,
                  "cycle24_five_fits" => () -> check_duty_cycle(24; FIVE...))
    t = @elapsed sol = f()
    println("\n", name, "  ", round(t; digits = 1), " s"); display(verdict_table(sol)); println()
    CSV.write(joinpath(out, "$(name)_verdict.csv"), verdict_table(sol))
    CSV.write(joinpath(out, "$name.csv"), artifacts(sol, :SimulationSolutionTable))
    save(joinpath(out, "$name.png"), artifacts(sol, :SimulationSolutionPlot))
end
