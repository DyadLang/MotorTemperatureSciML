using CSV, DataFrames
using Statistics: mean

# The README and docs/duty-cycle-check.md quote these numbers.
@testset "Saved scores of the 54 test cycles" begin
    data = joinpath(pkgdir(MotorTemperatureSciMLDemo), "assets", "data")
    split_file = read(joinpath(data, "split.json"), String)
    test_ids = parse.(Int, split(match(r"\"test\":\s*\[([^\]]*)\]", split_file)[1], ","))
    for (file, winding, magnet, correct, clear) in (
            ("network_one_cycle", 4.9, 4.5, 47, 16), ("network_five_cycles", 2.2, 2.5, 50, 33),
            ("formulas_one_cycle", 3.2, 4.1, 50, 15), ("formulas_five_cycles", 2.2, 2.8, 51, 32),
        )
        s = CSV.read(joinpath(data, "test_scores_$file.csv"), DataFrame)
        @test sort(s.cycle) == sort(test_ids)
        @test round(mean(s.winding_rms_C); digits = 1) == winding
        @test round(mean(s.magnet_rms_C); digits = 1) == magnet
        hot = (s.measured_winding_C .> 120) .| (s.measured_magnet_C .> 90)
        predicted_hot = (s.winding_peak_C .> 120) .| (s.magnet_peak_C .> 90)
        @test count(hot .== predicted_hot) == correct
        @test count(!=("bench test"), s.verdict) == clear
        @test !any((s.verdict .== "within limits") .& hot)
        @test !any((s.verdict .== "too hot") .& .!hot)
    end
end
