# Writes the time per torque and speed cell of the fitted cycles.
#   fitted_conditions.jl PROFILE_DIR
using MotorTemperatureSciMLDemo, CSV
data(f) = joinpath(@__DIR__, "..", "assets", "data", f)
for (name, ids) in ("one_cycle" => [79], "five_cycles" => [79, 20, 27, 65, 75])
    p = [read_parquet(joinpath(ARGS[1], "profile_$id.parquet")) for id in ids]
    CSV.write(data("conditions_$name.csv"), fitted_conditions(p))
end
