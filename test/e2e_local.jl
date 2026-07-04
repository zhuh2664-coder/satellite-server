#!/usr/bin/env julia
# 本地端到端测试：协调器 + 2 颗卫星，跑通 1 个 tick 循环
#
# 验证：注册 → tick → 传播 → 位置上报 → 邻居广播 → ISL 评估 → 指标输出
#
# 用法：julia --project=. test/e2e_local.jl

using Pkg
Pkg.activate(joinpath(@__DIR__, ".."))

using SatelliteServer
using Sockets

println("=" ^ 60)
println("E2E 本地测试: 协调器 + 2 颗卫星")
println("=" ^ 60)

# 参数：2 颗卫星，1 个轨道面（最小可测）
T = 2
P = 1
port = 9988  # 避免和其他测试冲突

# 1. 后台启动协调器
println("[test] 启动协调器 (port=$port, T=$T)...")
coord_task = Threads.@spawn begin
    try
        run_coordinator(;
            T=T, P=P, F=0, alt_km=550.0, inc_deg=53.0,
            port=port, step_s=600.0, total_s=600.0,  # 只跑 1 步
            metrics_file="/tmp/e2e_metrics.csv",
        )
    catch e
        println("[test] 协调器异常: ", e)
    end
end

# 等协调器开始监听
sleep(2)

# 2. 启动 2 颗卫星
println("[test] 启动卫星 1...")
sat1_task = Threads.@spawn begin
    config = SatelliteConfig(;
        sat_id=1, T=T, P=P, F=0, alt_km=550.0, inc_deg=53.0,
        coordinator_host="127.0.0.1", coordinator_port=port,
        step_s=600.0, total_s=600.0,
    )
    try
        run_server(config)
    catch e
        println("[test] 卫星1异常: ", e)
    end
end

sleep(1)

println("[test] 启动卫星 2...")
sat2_task = Threads.@spawn begin
    config = SatelliteConfig(;
        sat_id=2, T=T, P=P, F=0, alt_km=550.0, inc_deg=53.0,
        coordinator_host="127.0.0.1", coordinator_port=port,
        step_s=600.0, total_s=600.0,
    )
    try
        run_server(config)
    catch e
        println("[test] 卫星2异常: ", e)
    end
end

# 3. 等所有任务完成（协调器跑完 1 步后发 shutdown）
wait(sat1_task)
wait(sat2_task)
wait(coord_task)

# 4. 检查指标文件
println("\n[test] 检查指标文件...")
metrics_path = "/tmp/e2e_metrics.csv"
if isfile(metrics_path)
    content = read(metrics_path, String)
    println("[test] 指标文件内容:")
    println(content)
    lines = split(content, "\n")
    if length(lines) >= 2 && !isempty(lines[2])
        println("✅ E2E 测试通过：协调器收集了指标")
    else
        println("⚠️  指标文件只有表头（无数据行）")
    end
else
    println("❌ 指标文件未生成")
end

println("\n[test] E2E 测试完成")
