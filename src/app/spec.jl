# What the Dyad analysis `PartialDutyCycleAppAnalysis` takes. The generated code refers to
# these types, so this file is included before it.

abstract type AbstractPartialDutyCycleAppAnalysisSpec <: AbstractAnalysisSpec end

@kwdef struct PartialDutyCycleAppAnalysisSpec <: AbstractPartialDutyCycleAppAnalysisSpec
    name::Symbol = :PartialDutyCycleAppAnalysis
    cycles::String = "71, 47, 24, 51, 36, 2"
    calibration::String = "dyad://MotorTemperatureSciMLDemo/data/fit_five_cycles.csv"
    conditions::String = "dyad://MotorTemperatureSciMLDemo/data/conditions_five_cycles.csv"
    port::Int = 8323
    overrides::Dict{SymbolicT, SymbolicT} = Dict{SymbolicT, SymbolicT}()
    __system::Union{Nothing, System} = nothing
end
