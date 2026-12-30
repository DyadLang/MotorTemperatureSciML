using MotorTemperatureSciMLDemo: thin
using Sockets: connect

@testset "Duty cycle app" begin
    # A single hot sample must stay visible in the shortened curve.
    y = zeros(10_000)
    y[4321] = 130.0
    short = thin(collect(0:0.5:4999.5), y)
    @test length(short.y) < 1000
    @test maximum(short.y) == 130.0

    app = MotorTemperatureSciMLDemo.DutyCycles.DutyCycleApp(; port = 18323).server
    origin = "http://localhost:$(app.port)"
    function ask(method, path; origin = origin)
        io = connect("127.0.0.1", app.port)
        write(io, "$method $path HTTP/1.1\r\nHost: localhost:$(app.port)\r\nOrigin: $origin\r\n\r\n")
        return read(io, String)
    end
    run_cycle(cycle; winding = 120) =
        ask("POST", "/run?cycle=$cycle&winding_limit=$winding&magnet_limit=90")

    @test occursin("<html", ask("GET", "/"))
    @test occursin("\"cycle\":71", ask("GET", "/setup"))
    # The same answers as the saved scores of these cycles.
    for (cycle, peak, answer) in (
            (71, "106.6", "within limits"), (47, "90.8", "within limits"), (24, "123.3", "too hot"),
            (51, "119.8", "bench test"), (36, "131.6", "bench test"), (2, "127.7", "bench test"),
        )
        page = run_cycle(cycle)
        @test occursin("\"answer\":\"$answer\"", page)
        @test occursin("\"predicted_peak\":$peak", page)
    end
    # A lower limit changes the answer of the same cycle.
    @test occursin("\"answer\":\"bench test\"", run_cycle(71; winding = 110))
    @test occursin("\"answer\":\"too hot\"", run_cycle(71; winding = 95))

    @test startswith(run_cycle(10), "HTTP/1.1 400")
    @test startswith(run_cycle(71; winding = "abc"), "HTTP/1.1 400")
    @test startswith(run_cycle(71; winding = 20), "HTTP/1.1 400")
    @test startswith(ask("POST", "/run?cycle=71"; origin = "http://other.example"), "HTTP/1.1 403")
    @test startswith(ask("GET", "/nothing"), "HTTP/1.1 404")

    # A second start closes the first one.
    again = MotorTemperatureSciMLDemo.DutyCycles.DutyCycleApp(; port = 18323).server
    @test !isopen(app)
    @test isopen(again)
    close(again)
    @test !isopen(again)
end
