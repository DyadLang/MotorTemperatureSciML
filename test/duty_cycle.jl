using MotorTemperatureSciMLDemo: margin_verdict, cycle_verdict, condition_cells, outside_share, fitted_conditions, verdict_table
using DataFrames: DataFrame

@testset "Duty cycle verdict rule" begin
    @test margin_verdict(111.9, 120, 8) == "within limits"
    @test margin_verdict(112.0, 120, 8) == "bench test"
    @test margin_verdict(128.1, 120, 8) == "too hot"
    # Outside the fitted conditions, not even a clear `too hot` is reported as a verdict.
    @test cycle_verdict("too hot", "within limits", 5.1, 5) == "bench test"
    @test cycle_verdict("too hot", "within limits", 5.0, 5) == "too hot"
    @test cycle_verdict("within limits", "bench test", 0, 5) == "bench test"

    # Cells are centered on multiples of 25 Nm and 600 rpm; the sign is ignored.
    @test condition_cells([12.4, -12.6], [299.0, 301.0]) == [(0, 0), (1, 1)]
    profile = (; time = 0:0.5:99.5, torque = fill(100.0, 200), motor_speed = fill(1200.0, 200))
    known = fitted_conditions([profile])
    @test only(known.seconds) == 100.0
    @test outside_share(profile.torque, profile.motor_speed, known) == 0
    @test outside_share(profile.torque, fill(3000.0, 200), known) == 100

    # The rule as it was frozen on the ten checking cycles, before the final score:
    # predicted winding and magnet peak, share outside, expected verdict (five-cycle fit).
    frozen = [(127.7, 93.4, 38.2, "bench test"), (42.9, 38.8, 0.0, "within limits"), (117.1, 95.3, 1.9, "too hot"),
        (123.3, 112.4, 0.0, "too hot"), (131.4, 43.8, 20.8, "bench test"), (121.6, 82.0, 0.0, "bench test"),
        (90.8, 77.8, 1.8, "within limits"), (119.7, 87.7, 1.6, "bench test"), (106.6, 76.7, 1.6, "within limits"), (104.9, 73.5, 0.8, "within limits")]
    for (w, m, out, expected) in frozen
        @test cycle_verdict(margin_verdict(w, 120, 8), margin_verdict(m, 90, 5), out, 5) == expected
    end
end

@testset "Duty cycle analyses" begin
    D = MotorTemperatureSciMLDemo.DutyCycles
    # Saved peaks. A change of the model, the fit or the solver changes them.
    for (analysis, winding, magnet, outside, expected) in (
            (D.Cycle71FiveFits, 106.6, 76.7, 1.6, "within limits"), (D.Cycle36OneFit, 102.4, 42.9, 23.3, "bench test"),
            (D.Cycle36FiveFits, 131.6, 43.8, 20.8, "bench test"), (D.Cycle2FiveFits, 127.7, 93.4, 38.2, "bench test"),
            # The same analysis runs on the formula model.
            (D.Cycle71Formulas, 103.9, 74.6, 1.6, "within limits"))
        t = verdict_table(analysis())
        @test t.predicted_peak_C[1] ≈ winding atol = 0.15
        @test t.predicted_peak_C[2] ≈ magnet atol = 0.15
        @test t.outside_fitted_conditions_pct[3] ≈ outside atol = 0.1
        @test t.verdict[3] == expected
    end
    # The peaks do not depend on the solver tolerance.
    tight = verdict_table(D.Cycle36FiveFits(; abstol = 1e-9, reltol = 1e-9))
    @test tight.predicted_peak_C[1] ≈ 131.6 atol = 0.1
    # A fit with the conditions of other cycles stops, before the solver runs.
    @test_throws "Use the conditions file of the same cycles" D.Cycle36OneFit(;
        calibration = "dyad://MotorTemperatureSciMLDemo/data/fit_five_cycles.csv")
end
