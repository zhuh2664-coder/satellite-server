# ===== 卫星服务器主体 + 事件循环 =====
#
# 每颗卫星启动后运行此事件循环：
#   1. 加载配置（sat_id + 星座参数 + 协调器地址）
#   2. 连接协调器，注册自己
#   3. 算自己的轨道根数 + ISL 邻居
#   4. 事件循环：
#      a. 接收 tick(t) → 传播到 t → 上报位置
#      b. 接收邻居位置 → 评估本地 ISL → 上报 ISL 边
#      c. 上报步进完成 → 等下一个 tick
#   5. 收到 shutdown → 退出

using SatelliteToolbox: KeplerianElements

export SatelliteServerState, run_server, init_satellite, step_satellite

"""
    SatelliteServerState

卫星服务器运行时状态。

# 字段
- `config::SatelliteConfig`: 启动配置
- `elements`: 本星轨道根数（KeplerianElements）
- `isl_neighbors::Vector{Int}`: ISL 邻居 id 列表
- `current_position::Vector{Float64}`: 当前 ECEF 位置 [x,y,z]（km）
- `current_velocity::Vector{Float64}`: 当前速度（km/s）
- `link::CoordinatorLink`: 与协调器的连接
- `step::Int`: 当前步数
"""
Base.@kwdef mutable struct SatelliteServerState
    config::SatelliteConfig = SatelliteConfig()
    elements::Any = nothing
    isl_neighbors::Vector{Int} = Int[]
    current_position::Vector{Float64} = [0.0, 0.0, 0.0]
    current_velocity::Vector{Float64} = [0.0, 0.0, 0.0]
    link::Union{CoordinatorLink,Nothing} = nothing
    step::Int = 0
end

"""
    init_satellite(config::SatelliteConfig) -> SatelliteServerState

初始化卫星：算根数 + 邻居，连协调器，注册。
"""
function init_satellite(config::SatelliteConfig)::SatelliteServerState
    state = SatelliteServerState(config=config)

    # 1. 算本星轨道根数（Walker-Delta 配置期）
    println("[server] 卫星 $(config.sat_id): 初始化轨道根数 (T=$(config.T), P=$(config.P), F=$(config.F))")
    elems = generate_walker_delta(
        T=config.T, P=config.P, F=config.F,
        alt_km=config.alt_km, inc_deg=config.inc_deg,
    )
    state.elements = elems[config.sat_id]

    # 2. 算 ISL 邻居（静态拓扑，O(1)，不需其他星位置）
    strategy = _resolve_topology(config.topology)
    state.isl_neighbors = isl_neighbors(strategy, config.sat_id, config.T, config.P)
    println("[server] 卫星 $(config.sat_id): ISL 邻居 = $(state.isl_neighbors)")

    # 3. 连接协调器
    println("[server] 卫星 $(config.sat_id): 连接协调器 $(config.coordinator_host):$(config.coordinator_port)")
    state.link = CoordinatorLink(config.coordinator_host, config.coordinator_port)
    connect_coordinator(state.link)

    # 4. 注册（告诉协调器本星存在）
    send_msg(state.link.socket, RegisterMsg(config.sat_id, config.listen_port))

    println("[server] 卫星 $(config.sat_id): 初始化完成")
    return state
end

"""
    step_satellite(state::SatelliteServerState, t_sec::Float64) -> Bool

执行一个仿真步：
  1. 传播到 t_sec
  2. 上报位置
  3. 接收邻居位置
  4. 评估本地 ISL
  5. 上报 ISL 边 + 步进完成
返回 true 继续，false 退出（收到 shutdown）。
"""
function step_satellite(state::SatelliteServerState, step::Int, t_sec::Float64)::Bool
    state.step = step

    # 1. 传播到 t_sec（单星独立）
    _propagate_single(state, t_sec)

    # 2. 上报位置
    send_position(state.link, state.config.sat_id, state.current_position)

    # 3. 接收 tick 确认 + 邻居位置
    neighbor_positions = recv_neighbor_positions(state.link)

    # 4. 评估本地 ISL
    edges = _evaluate_isls(state, neighbor_positions)

    # 5. 上报 ISL 边 + 步进完成
    send_isl_report(state.link, state.config.sat_id, edges)
    send_step_done(state.link, state.config.sat_id, step)

    return true
end

"""
    run_server(config::SatelliteConfig)

卫星服务器主入口：初始化 → 事件循环（等 tick → 步进 → 上报）→ shutdown。
"""
function run_server(config::SatelliteConfig = load_config())
    println("=" ^ 60)
    println("SatelliteServer 启动 — 卫星 $(config.sat_id)")
    println("=" ^ 60)

    # 1. 初始化
    state = init_satellite(config)

    # 2. 事件循环
    try
        while true
            # 等协调器的 tick
            result = recv_tick(state.link)
            result === nothing && break  # shutdown

            step, t_sec = result
            println("[server] 卫星 $(config.sat_id): 步进 $step, t=$(t_sec)s")

            # 执行步
            step_satellite(state, step, t_sec)
        end
    catch e
        println("[server] 卫星 $(config.sat_id): 异常退出 — $e")
        rethrow(e)
    end

    println("[server] 卫星 $(config.sat_id): 关闭")
end

# ── 内部辅助函数 ──

"""解析拓扑策略名 → 策略实例"""
function _resolve_topology(name::Symbol)
    table = Dict(
        :grid_plus => GridPlusStrategy,
        :honeycomb => HoneycombStrategy,
        :spiral => SpiralStrategy,
        :ring => RingStrategy,
        :tshape => TShapeStrategy,
        :mesh => MeshStrategy,
    )
    haskey(table, name) || error("未知拓扑策略: $name")
    return table[name]()
end

"""单星传播到 t_sec，更新位置（和速度）"""
function _propagate_single(state::SatelliteServerState, t_sec::Float64)
    elems = [state.elements]  # 包装成单元素数组调批量版（兼容现有接口）
    pos = propagate_to_ecef(elems, [0.0, t_sec]; propagator=TwoBodyPropagator())
    state.current_position = [pos[1, 2, 1], pos[1, 2, 2], pos[1, 2, 3]]
    # TODO: 速度更新（需要 propagate_to_ecef_with_vel，ISL 评估的激光终端检查需要速度）
end

"""评估本地 ISL 边"""
function _evaluate_isls(state::SatelliteServerState, neighbor_positions::Dict{Int,Vector{Float64}})
    constraints = LEO_DEFAULTS  # TODO: 从 config 读约束预设
    results = Tuple{Int,Bool,Float64}[]
    pos_a = (state.current_position[1], state.current_position[2], state.current_position[3])

    for nb_id in state.isl_neighbors
        haskey(neighbor_positions, nb_id) || continue
        pos_b = neighbor_positions[nb_id]
        pos_b_t = (pos_b[1], pos_b[2], pos_b[3])
        avail, _d, _los, delay, _det = evaluate_isl(pos_a, pos_b_t; constraints=constraints)
        push!(results, (nb_id, avail, delay))
    end
    return results
end
