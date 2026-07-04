#!/usr/bin/env julia
# 卫星服务器入口脚本（每颗卫星启动的 main）
#
# K8s 部署时，StatefulSet Pod 的 ENTRYPOINT 指向此脚本。
# sat_id 从 Pod hostname（satellite-N）自动提取。
#
# 用法：
#   julia --project=. bin/server.jl                    # 用默认配置
#   julia --project=. bin/server.jl config/custom.toml # 用自定义配置
#   SAT_ID=5 julia --project=. bin/server.jl           # 用环境变量

using Pkg
Pkg.activate(@__DIR__ * "/..")

using SatelliteServer

# 配置文件路径（命令行参数 or 默认）
config_path = length(ARGS) > 0 ? ARGS[1] : "config/satellite.toml"

println("[main] 加载配置: $config_path")
config = load_config(config_path)
println("[main] 卫星 $(config.sat_id): T=$(config.T) P=$(config.P) alt=$(config.alt_km)km")

# 启动服务器（阻塞，直到收到 shutdown）
run_server(config)
