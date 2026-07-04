# ===== 协调器（Coordinator）=====
#
# 卫星仿真的中央协调进程。每颗卫星一个 TCP 连接到这里。
# coordinator 职责：
#   1. accept 所有卫星连接（register）
#   2. 每轮：广播 tick → 收集位置 → 按拓扑邻居下发 neighbor_positions → 收 step_done
#   3. 全部步完成后广播 shutdown
#
# 通信协议见 comm.jl：4字节长度头 + JSON。
# 消息类型：register/position/isl_report/step_done（星→协调器），
#           tick/neighbor_positions/shutdown（协调器→星）。
#
# 探索点 6：邻居位置下发策略（按拓扑邻居 vs 全量广播）。

using Sockets
using JSON
using Dates

export CoordinatorConfig, CoordinatorState, run_coordinator

"""
    CoordinatorConfig

协调器配置。

# 字段
- `port::Int`：监听端口（默认 9999，与卫星侧 COORDINATOR_PORT 一致）
- `T::Int`：卫星总数
- `P::Int`：轨道面数
- `total_steps::Int`：总仿真步数
- `step_s::Float64`：每步秒数
- `topology::Symbol`：拓扑策略（用于算邻居，默认 :grid_plus）
- `neighbor_mode::Symbol`：邻居下发模式 :topo（按拓扑邻居）或 :broadcast（全量）
"""
Base.@kwdef struct CoordinatorConfig
    port::Int = 9999
    T::Int = 66
    P::Int = 6
    total_steps::Int = 96          # ~一个轨道周期（5740s / 60s）
    step_s::Float64 = 60.0
    topology::Symbol = :grid_plus
    neighbor_mode::Symbol = :topo   # 探索点 6：:topo 或 :broadcast
end

"""
    CoordinatorState

协调器运行时状态。

# 字段
- `config::CoordinatorConfig`
- `connections::Dict{Int,TCPSocket}`：sat_id → 该星的 TCP socket
- `positions::Dict{Int,Vector{Float64}}`：当前轮各星位置
- `topo_neighbors::Dict{Int,Vector{Int}}`：sat_id → 静态拓扑邻居列表
"""
mutable struct CoordinatorState
    config::CoordinatorConfig
    connections::Dict{Int,TCPSocket}
    positions::Dict{Int,Vector{Float64}}
    topo_neighbors::Dict{Int,Vector{Int}}
end

CoordinatorState(config::CoordinatorConfig) = CoordinatorState(
    config, Dict{Int,TCPSocket}(), Dict{Int,Vector{Float64}}(), Dict{Int,Vector{Int}}())

# ── 消息收发（复用 comm.jl 的 send_msg/recv_msg 协议）──

"""发送消息到指定卫星 socket。"""
send_to(sock::TCPSocket, msg) = send_msg(sock, msg)

"""广播消息到所有卫星。"""
function broadcast_all(state::CoordinatorState, msg)
    for (sat_id, sock) in state.connections
        try
            send_to(sock, msg)
        catch e
            println("[coordinator] 广播到卫星 $sat_id 失败: ", e)
        end
    end
end

"""下发邻居位置给指定卫星（探索点 6：:topo 按拓扑邻居 / :broadcast 全量）。"""
function send_neighbor_positions(state::CoordinatorState, sat_id::Int)
    sock = state.connections[sat_id]
    if state.config.neighbor_mode === :broadcast
        # 候选 B：全量广播所有位置
        positions = state.positions
    else
        # 候选 A：只下发该星的拓扑邻居位置
        neighbors = get(state.topo_neighbors, sat_id, Int[])
        positions = Dict(nid => state.positions[nid] for nid in neighbors if haskey(state.positions, nid))
    end
    # NeighborPositionsMsg 的 positions 字段是 Dict{Int,Vector{Float64}}
    # JSON 序列化后 key 变 String，卫星侧 recv_neighbor_positions 会 parse(Int, k) 还原
    msg = Dict("type" => "neighbor_positions", "positions" => positions)
    send_to(sock, msg)
end

# ── 主循环 ──

"""
    run_coordinator(config::CoordinatorConfig)

协调器主入口。阻塞运行直到所有步完成。

流程：
1. listen(port)，accept 直到注册了 T 颗卫星
2. 计算每颗星的静态拓扑邻居
3. 每步：广播 tick → 收 position → 下发 neighbor_positions → 收 step_done
4. 全部步完成后广播 shutdown
"""
function run_coordinator(config::CoordinatorConfig = CoordinatorConfig())
    state = CoordinatorState(config)

    println("[coordinator] 启动，监听端口 $(config.port)，等待 $(config.T) 颗卫星注册...")
    server = listen(config.port)

    # 1. 注册阶段：accept 直到所有卫星连接
    register_count = 0
    while register_count < config.T
        sock = accept(server)
        # 读取 register 消息
        msg = recv_msg(sock)
        if msg["type"] == "register"
            sat_id = msg["sat_id"]
            state.connections[sat_id] = sock
            register_count += 1
            println("[coordinator] 卫星 $sat_id 已注册 ($register_count/$(config.T))")
        else
            println("[coordinator] 警告：注册阶段收到非 register 消息: ", msg["type"])
        end
    end
    close(server)
    println("[coordinator] 所有 $(config.T) 颗卫星注册完成")

    # 2. 计算静态拓扑邻居（探索点 6 候选 A 用）
    if config.neighbor_mode === :topo
        strategy = _resolve_strategy(config.topology)
        for sat_id in keys(state.connections)
            state.topo_neighbors[sat_id] = isl_neighbors(strategy, sat_id, config.T, config.P)
        end
        println("[coordinator] 拓扑邻居计算完成（模式 :topo）")
    else
        println("[coordinator] 邻居模式 :broadcast（全量下发）")
    end

    # 3. 仿真主循环
    # 卫星侧 step_satellite 流程：send_position → recv_neighbor_positions(阻塞) → 评估ISL → send_isl_report → send_step_done
    # 因此协调器每步必须按以下顺序，否则死锁（卫星卡在等 neighbor_positions）：
    #   ① 广播 tick
    #   ② 收所有星的 position（此时卫星在阻塞等 neighbor_positions）
    #   ③ 下发所有星的 neighbor_positions（解锁卫星）
    #   ④ 收所有星的 step_done（卫星此时评估 ISL 并发送）
    for step in 1:config.total_steps
        t_sec = (step - 1) * config.step_s

        # ① 广播 tick
        broadcast_all(state, Dict("type" => "tick", "step" => step, "t_sec" => t_sec))

        # ② 并发收所有星的 position
        empty!(state.positions)
        pos_tasks = [@async try
            sock = state.connections[sat_id]
            # 读直到拿到 position（卫星此阶段只发 position）
            local pos = Float64[]
            while true
                msg = recv_msg(sock)
                if msg["type"] == "position"
                    pos = Float64.(msg["position"])
                    break
                end
            end
            (sat_id, pos)
        catch e
            println("[coordinator] 收卫星 $sat_id position 失败: ", e)
            (sat_id, Float64[])
        end for sat_id in keys(state.connections)]
        for t in pos_tasks
            sid, pos = fetch(t)
            state.positions[sid] = pos
        end

        # ③ 下发所有星的 neighbor_positions（解锁卫星，使其评估 ISL）
        for sat_id in keys(state.connections)
            send_neighbor_positions(state, sat_id)
        end

        # ④ 并发收所有星的 step_done（卫星此时发 isl_report + step_done）
        done_tasks = [@async try
            sock = state.connections[sat_id]
            # 读直到拿到 step_done（期间可能收到 isl_report）
            while true
                msg = recv_msg(sock)
                if msg["type"] == "step_done"
                    return sat_id
                elseif msg["type"] == "isl_report"
                    # ISL 报告（本版暂不聚合，预留 metrics 扩展）
                    continue
                end
            end
        catch e
            println("[coordinator] 收卫星 $sat_id step_done 失败: ", e)
            sat_id
        end for sat_id in keys(state.connections)]
        for t in done_tasks
            wait(t)
        end

        step % 10 == 0 || step == config.total_steps ?
            println("[coordinator] 步 $step/$(config.total_steps) 完成 ($(length(state.positions)) 星位置)") : nothing
    end

    # 4. 广播 shutdown
    println("[coordinator] 仿真完成，广播 shutdown")
    broadcast_all(state, Dict("type" => "shutdown"))
    for (_, sock) in state.connections
        close(sock)
    end
    println("[coordinator] 已关闭所有连接")
end

# 拓扑策略名 → 类型（复用 server.jl 的 _resolve_topology 逻辑）
function _resolve_strategy(name::Symbol)
    if name === :grid_plus
        GridPlusStrategy()
    elseif name === :honeycomb
        HoneycombStrategy()
    elseif name === :ring
        RingStrategy()
    elseif name === :spiral
        SpiralStrategy()
    elseif name === :tshape
        TShapeStrategy()
    elseif name === :mesh
        MeshStrategy()
    else
        error("未知拓扑策略: $name")
    end
end
