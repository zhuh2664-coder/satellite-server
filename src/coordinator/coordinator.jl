# ===== 协调器（Coordinator）：分布式仿真的控制中心 =====
#
# 职责：
#   1. TCP server：接受所有卫星连接
#   2. 时间步进 barrier：每步等所有卫星上报 → 广播 tick
#   3. 位置收集：收齐 N 颗星位置 → 建全局矩阵
#   4. 邻居位置广播：按拓扑关系发给每星它的邻居位置
#   5. ISL 边汇总：收齐各星上报 → 去重成全局邻接表
#   6. 集中路由：Floyd-Warshall 全对最短路径
#   7. 指标聚合：连通性/时延/容量 → 输出 CSV

using Sockets
using LinearAlgebra
using Printf

export CoordinatorState, run_coordinator, start_coordinator

"""
    CoordinatorState

协调器运行时状态。
"""
Base.@kwdef mutable struct CoordinatorState
    n_satellites::Int = 0
    T::Int = 0
    P::Int = 0
    alt_km::Float64 = 550.0
    inc_deg::Float64 = 53.0
    step_s::Float64 = 60.0
    total_s::Float64 = 5740.0
    listen_port::Int = 9999
    # 运行时
    connections::Dict{Int,TCPSocket} = Dict{Int,TCPSocket}()  # sat_id → socket
    positions::Matrix{Float64} = zeros(0, 3)                   # N×3 全局位置
    available_isls::Vector{Tuple{Int,Int}} = Tuple{Int,Int}[]
    isl_weights::Vector{Float64} = Float64[]
    # 邻居表（静态拓扑，配置期算一次）
    neighbor_table::Dict{Int,Vector{Int}} = Dict{Int,Vector{Int}}()
    # 指标输出
    metrics_file::String = "metrics.csv"
end

"""
    run_coordinator(; T, P, F, alt_km, inc_deg, port, step_s, total_s, metrics_file)

启动协调器，等待卫星连接，运行仿真循环。

# 关键流程（每步）：
  1. 等所有卫星注册（n_satellites 个连接）
  2. 广播 tick(step, t_sec) → 所有卫星
  3. 收齐所有卫星的 PositionReport → 建全局位置矩阵
  4. 按拓扑关系广播 NeighborPositions 给每星
  5. 收齐所有卫星的 IslEdgeReport → 去重成全局邻接表
  6. 收齐所有卫星的 StepDone
  7. 集中算 Floyd-Warshall → D 矩阵
  8. 算指标 → 输出 CSV
  9. 推进 step+1
"""
function run_coordinator(;
    T::Int=66, P::Int=6, F::Int=2,
    alt_km::Float64=550.0, inc_deg::Float64=53.0,
    port::Int=9999, step_s::Float64=60.0, total_s::Float64=5740.0,
    metrics_file::String="metrics.csv",
    topology::Symbol=:grid_plus,
)
    state = CoordinatorState(;
        n_satellites=T, T=T, P=P, alt_km=alt_km, inc_deg=inc_deg,
        step_s=step_s, total_s=total_s, listen_port=port,
        metrics_file=metrics_file,
    )

    # 1. 算静态邻居表（GridPlus 等，O(1) 每星）
    strategy = _resolve_topology(topology)
    for sat_id in 1:T
        state.neighbor_table[sat_id] = isl_neighbors(strategy, sat_id, T, P)
    end
    println("[coord] 邻居表计算完成（$(T) 颗星）")

    # 2. 启动 TCP server, 等所有卫星连接
    state.positions = zeros(Float64, T, 3)
    println("[coord] listen port $port, waiting for $T satellites...")
    server = listen(port)
    _wait_for_registrations(state, server)
    close(server)
    println("[coord] 所有 $(T) 颗卫星已连接")

    # 3. 打开指标文件（写表头）
    open(metrics_file, "w") do io
        println(io, "step,t_sec,connected,isl_count,avg_latency_ms,max_latency_ms,diameter_hops,coverage_ratio")
    end

    # 4. 仿真步进循环
    n_steps = Int(round(total_s / step_s))
    for step in 1:n_steps
        t_sec = (step - 1) * step_s
        println("[coord] 步进 $step/$n_steps, t=$(t_sec)s")

        # 4a. 广播 tick
        _broadcast_tick(state, step, t_sec)

        # 4b. 收齐位置
        _collect_positions(state)

        # 4c. 广播邻居位置
        _broadcast_neighbor_positions(state)

        # 4d. 收齐 ISL 边上报
        _collect_isl_reports(state)

        # 4e. 收齐 StepDone（确认所有卫星完成）
        _collect_step_done(state, step)

        # 4f. 集中算路由
        D = _compute_routing(state)

        # 4g. 算指标 + 输出
        _compute_and_output_metrics(state, D, step, t_sec)
    end

    # 5. 广播 shutdown
    _broadcast_shutdown(state)
    println("[coord] 仿真完成，指标已写入 $(metrics_file)")

    # 6. 关闭所有连接
    for (sat_id, sock) in state.connections
        try; close(sock); catch; end
    end
end

# ── 内部函数 ──

"""等所有卫星注册"""
function _wait_for_registrations(state::CoordinatorState, server::Base.IOServer)
    registered = Set{Int}()
    while length(registered) < state.n_satellites
        sock = accept(server)
        # 读注册消息
        msg = _recv_msg(sock)
        if msg["type"] == "register"
            sat_id = msg["sat_id"]
            state.connections[sat_id] = sock
            push!(registered, sat_id)
            print("\r[coord] 已注册 $(length(registered))/$(state.n_satellites) 颗卫星    ")
        end
    end
    println()
end

"""广播 tick 给所有卫星"""
function _broadcast_tick(state::CoordinatorState, step::Int, t_sec::Float64)
    msg = Dict("type" => "tick", "step" => step, "t_sec" => t_sec)
    for (sat_id, sock) in state.connections
        _send_msg(sock, msg)
    end
end

"""收齐所有卫星的位置上报"""
function _collect_positions(state::CoordinatorState)
    for (sat_id, sock) in state.connections
        msg = _recv_msg(sock)
        if msg["type"] == "position"
            state.positions[sat_id, 1] = msg["position"][1]
            state.positions[sat_id, 2] = msg["position"][2]
            state.positions[sat_id, 3] = msg["position"][3]
        end
    end
end

"""广播每星的邻居位置"""
function _broadcast_neighbor_positions(state::CoordinatorState)
    for (sat_id, sock) in state.connections
        neighbors = get(state.neighbor_table, sat_id, Int[])
        # 构造邻居位置字典
        nb_pos = Dict{String,Vector{Float64}}()
        for nb_id in neighbors
            nb_pos[string(nb_id)] = [state.positions[nb_id, 1],
                                      state.positions[nb_id, 2],
                                      state.positions[nb_id, 3]]
        end
        msg = Dict("type" => "neighbor_positions", "positions" => nb_pos)
        _send_msg(sock, msg)
    end
end

"""收齐所有卫星的 ISL 边上报"""
function _collect_isl_reports(state::CoordinatorState)
    edge_set = Set{Tuple{Int,Int}}()
    weight_map = Dict{Tuple{Int,Int},Float64}()
    for (sat_id, sock) in state.connections
        msg = _recv_msg(sock)
        if msg["type"] == "isl_report"
            for edge in msg["edges"]
                nb_id = Int(edge[1])
                available = Bool(edge[2])
                delay = Float64(edge[3])
                if available
                    e = sat_id < nb_id ? (sat_id, nb_id) : (nb_id, sat_id)
                    push!(edge_set, e)
                    weight_map[e] = delay
                end
            end
        end
    end
    state.available_isls = collect(edge_set)
    state.isl_weights = [get(weight_map, e, Inf) for e in state.available_isls]
end

"""收齐所有卫星的 StepDone"""
function _collect_step_done(state::CoordinatorState, step::Int)
    for (sat_id, sock) in state.connections
        msg = _recv_msg(sock)
        # type 应为 "step_done"，但即使不是也继续（容错）
    end
end

"""集中算路由（Floyd-Warshall）"""
function _compute_routing(state::CoordinatorState)
    T = state.T
    isempty(state.available_isls) && return fill(Inf, T, T)
    A = fill(Inf, T, T)
    for i in 1:T; A[i,i] = 0.0; end
    for (k, (i,j)) in enumerate(state.available_isls)
        w = state.isl_weights[k]
        A[i,j] = min(A[i,j], w)
        A[j,i] = min(A[j,i], w)
    end
    # Floyd-Warshall
    for k in 1:T, i in 1:T, j in 1:T
        nd = A[i,k] + A[k,j]
        if nd < A[i,j]
            A[i,j] = nd
        end
    end
    return A
end

"""算指标 + 输出 CSV"""
function _compute_and_output_metrics(state::CoordinatorState, D::Matrix{Float64}, step::Int, t_sec::Float64)
    T = state.T
    # 连通性
    finite_pairs = 0
    total_pairs = T * (T - 1)
    latencies = Float64[]
    for i in 1:T, j in (i+1):T
        if isfinite(D[i,j])
            finite_pairs += 1
            push!(latencies, D[i,j])
        end
    end
    connected = finite_pairs == total_pairs
    coverage_ratio = finite_pairs / total_pairs
    avg_latency = isempty(latencies) ? Inf : sum(latencies) / length(latencies)
    max_latency = isempty(latencies) ? Inf : maximum(latencies)
    # 直径（最大有限跳数，近似用 latency/typical_per_hop）
    diameter = isempty(latencies) ? 0 : Int(round(max_latency / 13.0))  # ~13ms/hop

    # 写 CSV
    open(state.metrics_file, "a") do io
        @printf(io, "%d,%.1f,%s,%d,%.2f,%.2f,%d,%.4f\n",
            step, t_sec, connected, length(state.available_isls),
            avg_latency, max_latency, diameter, coverage_ratio)
    end
end

"""广播 shutdown"""
function _broadcast_shutdown(state::CoordinatorState)
    msg = Dict("type" => "shutdown")
    for (sat_id, sock) in state.connections
        try; _send_msg(sock, msg); catch; end
    end
end

# ── 消息序列化（4字节长度头 + JSON，与 comm.jl 一致）──

function _send_msg(sock::TCPSocket, msg::Dict)
    json_str = JSON.json(msg)
    data = codeunits(json_str)
    n = length(data)
    write(sock, UInt32(n))
    write(sock, data)
    flush(sock)
end

function _recv_msg(sock::TCPSocket)
    len_bytes = read(sock, 4)
    n = reinterpret(UInt32, len_bytes)[1]
    data = read(sock, n)
    return JSON.parse(String(data))
end

# _resolve_topology 复用 server.jl 的定义（不重复定义）
