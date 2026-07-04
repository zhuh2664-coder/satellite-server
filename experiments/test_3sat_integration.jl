# ===== P1.5 集成测试：1 coordinator + 3 satellite 本地跑通 =====
#
# 用 @async 在单进程内并行运行 coordinator 和 3 颗卫星，
# 验证完整通信闭环：register → tick → position → neighbor_positions → step_done → shutdown
#
# 用法：julia --project=. experiments/test_3sat_integration.jl

using Pkg
Pkg.activate(dirname(dirname(@__FILE__)))

using SatelliteServer
using Sockets
using Printf

const T_TEST = 3
const P_TEST = 1       # 单轨道面，3 星
const STEPS_TEST = 3
const PORT_TEST = 9998 # 避免与默认 9999 冲突

println("=" ^ 60)
println("P1.5 集成测试：1 coordinator + $T_TEST satellite, $STEPS_TEST 步")
println("=" ^ 60)

# coordinator 配置（:topo 模式，3 星 ring 邻居）
coord_config = CoordinatorConfig(;
    port = PORT_TEST,
    T = T_TEST,
    P = P_TEST,
    total_steps = STEPS_TEST,
    step_s = 60.0,
    topology = :ring,     # ring 最简单，3 星环
    neighbor_mode = :topo,
)

# 卫星配置
function make_sat_config(sat_id::Int)::SatelliteConfig
    SatelliteConfig(;
        sat_id = sat_id,
        T = T_TEST,
        P = P_TEST,
        F = 0,             # 单面，F=0
        alt_km = 550.0,
        inc_deg = 53.0,
        topology = :ring,
        coordinator_host = "127.0.0.1",
        coordinator_port = PORT_TEST,
        step_s = 60.0,
        total_s = STEPS_TEST * 60.0,
    )
end

# 启动 coordinator（异步 task）
println("[test] 启动 coordinator (port=$PORT_TEST)...")
coord_task = @async try
    run_coordinator(coord_config)
    :coordinator_done
catch e
    println("[test] coordinator 异常: ", e)
    :coordinator_failed
end

# 等 coordinator 开始 listen
sleep(1)

# 启动 3 颗卫星（各异步 task）
sat_tasks = []
for sat_id in 1:T_TEST
    println("[test] 启动卫星 $sat_id...")
    cfg = make_sat_config(sat_id)
    t = @async try
        run_server(cfg)
        :sat_done
    catch e
        println("[test] 卫星 $sat_id 异常: ", e)
        :sat_failed
    end
    push!(sat_tasks, t)
    sleep(0.3)  # 错开启动，避免同时注册
end

# 等待所有 task 完成（超时保护）
println("[test] 等待仿真完成（最多 30s）...")
deadline = time() + 30
global coord_result = nothing
global sat_results = fill(:timeout, T_TEST)

while time() < deadline
    # 检查 coordinator
    if istaskdone(coord_task)
        global coord_result = fetch(coord_task)
    end
    # 检查卫星
    all_done = true
    for (i, t) in enumerate(sat_tasks)
        if istaskdone(t)
            global sat_results[i] = fetch(t)
        else
            all_done = false
        end
    end
    coord_done = coord_result !== nothing
    (coord_done && all_done) && break
    sleep(0.5)
end

println()
println("=" ^ 60)
println("【集成测试结果】")
println("=" ^ 60)
println("coordinator: ", coord_result)
for i in 1:T_TEST
    println("卫星 $i: ", sat_results[i])
end

# 判定
all_ok = coord_result === :coordinator_done && all(r === :sat_done for r in sat_results)
println()
if all_ok
    println("✅ P1.5 集成测试通过：1 coordinator + $T_TEST satellite 跑完 $STEPS_TEST 步")
else
    println("❌ 集成测试未完全通过（部分超时或失败）")
    println("   注意：若 coordinator 卡在等待注册，可能是卫星连接时机问题")
end
