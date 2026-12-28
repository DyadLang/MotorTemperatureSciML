# The Dyad analysis `DutyCycleApp`: a tab in Dyad Studio to select a duty cycle and run it.
#
# The analysis compiles the model once and starts a small web server for this computer
# only. Each press of Run on the page (app.html) solves the Dyad model again. The app uses
# the same analysis and the same rule as `Cycle71FiveFits`.

using Sockets: Sockets, @ip_str, accept, listenany

# The range of temperature limits that the page accepts, in °C.
const APP_LIMITS = (60.0, 200.0)

"""
    check_duty_cycle(cycle; calibration, conditions, winding_limit = 120, magnet_limit = 90)

Solve the neural model over one measured duty cycle and compare its peaks with the limits.
"""
function check_duty_cycle(cycle::Integer; kwargs...)
    model = Models.Tests.TestTNNProfile(; name = :TestTNNProfile, data_file = profile_uri(cycle))
    return run_analysis(PartialDutyCycleCheckAnalysisSpec(; model, kwargs...))
end

"Say why the rule gives its answer."
function verdict_reason(table, spec)
    outside = table.outside_fitted_conditions_pct[3]
    if outside > spec.max_outside
        return "$outside % of the time is outside the fitted torque and speed. " *
            "The maximum is $(spec.max_outside) %."
    end
    answer = table.verdict[3]
    answer == "within limits" &&
        return "Both predicted peaks are below their limits by more than the allowance."
    parts = map(filter(i -> table.verdict[i] == answer, 1:2)) do i
        margin = table.margin_C[i]
        side = margin < 0 ? "above" : "below"
        return "The predicted $(lowercase(table.item[i])) peak is $(abs(margin)) °C $side " *
            "its limit. The allowance is $(table.allowance_C[i]) °C."
    end
    return join(parts, " ")
end

"Keep the lowest and highest sample of each short interval, so that no peak is lost."
function thin(t, y; intervals = 400)
    step = max(1, cld(length(t), intervals))
    keep = Int[1]
    for block in Iterators.partition(eachindex(t), step)
        append!(keep, sort([block[argmin(view(y, block))], block[argmax(view(y, block))]]))
    end
    keep = unique(push!(keep, length(t)))
    return (; h = t[keep] ./ 3600, y = y[keep])
end

"""
    DutyCycleAppServer

The settings and the server of the app. `close(server)` stops it.
"""
mutable struct DutyCycleAppServer
    const cycles::Vector{Int}
    const files::@NamedTuple{calibration::String, conditions::String}
    const server::Sockets.TCPServer
    const port::Int
    const one_at_a_time::ReentrantLock
    task::Task
    function DutyCycleAppServer(cycles, files, server, port)
        return new(cycles, files, server, port, ReentrantLock())
    end
end
Base.isopen(x::DutyCycleAppServer) = isopen(x.server)
# Waits for the background task: Julia crashes if it exits while another thread compiles.
function Base.close(x::DutyCycleAppServer)
    close(x.server)
    return wait(x.task; throw = false)
end
address(x::DutyCycleAppServer) = "http://localhost:$(x.port)"

"The duty cycles in the list, with their torque and speed."
function app_setup(x::DutyCycleAppServer)
    cycles = map(x.cycles) do cycle
        p = load_profile(cycle)
        return (;
            cycle, hours = p.time[end] / 3600,
            torque = thin(p.time, p.torque), speed = thin(p.time, p.motor_speed),
        )
    end
    return (; cycles, limits = (; winding = 120, magnet = 90), range = APP_LIMITS)
end

"Solve one duty cycle. Returns everything the page shows."
function app_run(x::DutyCycleAppServer, args)
    cycle = parse(Int, args["cycle"])
    cycle in x.cycles || throw(ArgumentError("cycle $cycle is not in the list"))
    winding_limit, magnet_limit = map(("winding_limit", "magnet_limit")) do key
        value = parse(Float64, args[key])
        first(APP_LIMITS) <= value <= last(APP_LIMITS) ||
            throw(ArgumentError("a limit must be from 60 to 200 °C"))
        return value
    end
    seconds = @elapsed sol = lock(x.one_at_a_time) do
        return check_duty_cycle(cycle; x.files..., winding_limit, magnet_limit)
    end
    table = verdict_table(sol)
    parts = map(((1, 4), (2, 1))) do (row, channel)
        return (;
            name = table.item[row], limit = table.limit_C[row],
            predicted_peak = table.predicted_peak_C[row],
            measured_peak = table.measured_peak_C[row],
            predicted = thin(sol.run.t, sol.run.predicted[channel, :]),
            measured = thin(sol.run.t, sol.run.measured[channel, :]),
        )
    end
    return (;
        cycle, seconds, answer = table.verdict[3],
        reason = verdict_reason(table, sol.spec), parts,
    )
end

app_json(x::Real) = isfinite(x) ? string(round(Float64(x); sigdigits = 6)) : "null"
app_json(x::Integer) = string(x)
app_json(x::AbstractString) = '"' * escape_string(x) * '"'
app_json(x::Union{AbstractVector, Tuple}) = "[" * join(app_json.(x), ",") * "]"
function app_json(x::NamedTuple)
    return "{" * join(("\"$k\":$(app_json(v))" for (k, v) in pairs(x)), ",") * "}"
end

function app_reply(io, status, type, body)
    return write(
        io, "HTTP/1.1 $status\r\nContent-Type: $type; charset=utf-8\r\n",
        "Content-Length: $(sizeof(body))\r\nCache-Control: no-store\r\n",
        "Connection: close\r\n\r\n", body
    )
end

function app_serve(x::DutyCycleAppServer, io)
    request = split(readline(io))
    headers = Dict{String, String}()
    while (line = readline(io)) != ""
        pair = split(line, ':'; limit = 2)
        length(pair) == 2 && (headers[lowercase(pair[1])] = strip(pair[2]))
    end
    length(request) >= 2 || return app_reply(io, "400 Bad Request", "text/plain", "")
    path, query = [split(request[2], '?'; limit = 2); ""][1:2]
    if request[1] == "GET" && path == "/"
        return app_reply(io, "200 OK", "text/html", read(joinpath(@__DIR__, "app.html")))
    elseif request[1] == "GET" && path == "/setup"
        return app_reply(io, "200 OK", "application/json", app_json(app_setup(x)))
    elseif request[1] == "POST" && path == "/run"
        # Only this page may start a run, not another site open in the same browser.
        get(headers, "origin", "") == "http://" * get(headers, "host", "?") ||
            return app_reply(io, "403 Forbidden", "text/plain", "")
        try
            args = Dict(split(p, '='; limit = 2) for p in split(query, '&') if '=' in p)
            return app_reply(io, "200 OK", "application/json", app_json(app_run(x, args)))
        catch err
            err isa Base.IOError && rethrow()
            message = first(sprint(showerror, err), 300)
            return app_reply(io, "400 Bad Request", "text/plain", message)
        end
    end
    return app_reply(io, "404 Not Found", "text/plain", "")
end

function answer_forever(x::DutyCycleAppServer)
    clients = Set{Sockets.TCPSocket}()
    return @sync begin
        while isopen(x)
            io = try
                accept(x.server)
            catch
                isopen(x) ? rethrow() : break
            end
            push!(clients, io)
            @async try
                app_serve(x, io)
            catch err
                err isa Union{Base.IOError, EOFError} ||
                    @error "Duty cycle app request failed" exception = err
            finally
                close(io)
                delete!(clients, io)
            end
        end
        foreach(close, collect(clients))      # browsers keep unused connections open
    end
end

struct DutyCycleAppSolution <: AbstractAnalysisSolution
    name::Symbol
    server::DutyCycleAppServer
end

# Dyad Studio loads this package again for every run, which would forget a server kept in
# here. So the running one is kept in `Main`, as `duty_cycle_app_server`.
function close_previous_app()
    invokelatest(isdefined, Main, :duty_cycle_app_server) || return
    return invokelatest(() -> close(Main.duty_cycle_app_server))
end

function DyadInterface.run_analysis(spec::PartialDutyCycleAppAnalysisSpec)
    close_previous_app()
    cycles = parse.(Int, split(spec.cycles, ','))
    files = (; spec.calibration, spec.conditions)
    @info "Compiling the model. The first run takes about 90 seconds."
    check_duty_cycle(first(cycles); files...)      # the page then opens ready
    port, server = listenany(ip"127.0.0.1", spec.port)
    x = DutyCycleAppServer(cycles, files, server, Int(port))
    x.task = errormonitor(Threads.@spawn answer_forever(x))
    atexit(() -> close(x))
    Core.eval(Main, :(global duty_cycle_app_server = $x))
    open_app_tab(x)
    return DutyCycleAppSolution(spec.name, x)
end

# This list has no plot, because Dyad Studio would open it over the tab.
DyadInterface.AnalysisSolutionMetadata(::DutyCycleAppSolution) =
    AnalysisSolutionMetadata(ArtifactMetadata[], Symbol[])

function Base.show(io::IO, ::MIME"text/plain", sol::DutyCycleAppSolution)
    state = isopen(sol.server) ? "open at $(address(sol.server))" : "stopped"
    return print(io, sol.name, ": ", state)
end

struct AppTab
    text::String
end
function Base.show(
        io::IO, ::MIME"application/vnd.julia-vscode.custompane+html", x::AppTab
    )
    return print(io, x.text)
end

"Show the app in an editor tab if Julia runs in Dyad Studio; otherwise print its address."
function open_app_tab(x::DutyCycleAppServer)
    tab = MIME(
        "application/vnd.julia-vscode.custompane+html;" *
            "id=duty-cycle-app;title=\"Duty cycle check\""
    )
    # The editor does not reload a tab given the same page twice, so each run gets its own
    # address.
    page = """
    <!DOCTYPE html>
    <html><body style="margin:0;padding:0;height:100vh;overflow:hidden">
    <iframe src="$(address(x))/?run=$(time_ns())"
      style="border:0;width:100%;height:100%"></iframe>
    </body></html>"""
    return try
        display(tab, AppTab(page))
    catch err
        err isa MethodError || rethrow()
        println("Open $(address(x))")
    end
end

export check_duty_cycle
