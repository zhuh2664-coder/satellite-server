#!/usr/bin/env julia
# 协调器入口脚本
#
# 用法：
#   julia --project=. bin/coordinator.jl                              # 默认66星
#   julia --project=. bin/coordinator.jl --T 24 --P 6 --steps 10      # 自定义
#   NEIGHBOR_MODE=broadcast julia --project=. bin/coordinator.jl      # 探索点6: 全量广播

using Pkg
Pkg.activate(@__DIR__ * "/..")

using SatelliteServer

# 解析命令行参数（简单版：--key value）
function parse_args(args)
    kw = Dict{Symbol,Any}()
    i = 1
    while i <= length(args)
        if startswith(args[i], "--")
            key = Symbol(args[i][3:end])
            val = i < length(args) ? args[i+1] : ""
            kw[key] = val
            i += 2
        else
            i += 1
        end
    end
    return kw
end

args_kw = parse_args(ARGS)

# 从环境变量 or 命令行读配置
T = haskey(args_kw, :T) ? parse(Int, args_kw[:T]) : parse(Int, get(ENV, "CONSTELLATION_T", "66"))
P_planes = haskey(args_kw, :P) ? parse(Int, args_kw[:P]) : parse(Int, get(ENV, "CONSTELLATION_P", "6"))
steps = haskey(args_kw, :steps) ? parse(Int, args_kw[:steps]) : 96
port = haskey(args_kw, :port) ? parse(Int, args_kw[:port]) : parse(Int, get(ENV, "COORDINATOR_PORT", "9999"))
step_s = haskey(args_kw, :step_s) ? parse(Float64, args_kw[:step_s]) : 60.0
topology = Symbol(get(ENV, "TOPOLOGY", haskey(args_kw, :topology) ? args_kw[:topology] : "grid_plus"))
neighbor_mode = Symbol(get(ENV, "NEIGHBOR_MODE", haskey(args_kw, :neighbor_mode) ? args_kw[:neighbor_mode] : "topo"))

config = CoordinatorConfig(;
    port = port,
    T = T,
    P = P_planes,
    total_steps = steps,
    step_s = step_s,
    topology = topology,
    neighbor_mode = neighbor_mode,
)

println("=" ^ 60)
println("协调器启动 — $T 颗卫星, $P_planes 个轨道面, $steps 步")
println("  port=$port, topology=$topology, neighbor_mode=$neighbor_mode")
println("=" ^ 60)

run_coordinator(config)
