# ===== 通信层（卫星 ↔ 协调器）=====
#
# 基于 TCP socket 的消息协议。每颗卫星与协调器保持一条 TCP 连接。
# 消息格式：4字节长度头 + JSON 载荷（简单、可读、跨语言）。
#
# 消息类型：
#   卫星 → 协调器：
#     - PositionReport(sat_id, position[3])
#     - IslEdgeReport(sat_id, [(neighbor_id, available, delay_ms), ...])
#     - StepDone(sat_id, step)
#     - Register(sat_id, listen_port)  # 启动时注册
#
#   协调器 → 卫星：
#     - Tick(step, t_sec)              # 时间步进
#     - NeighborPositions(Dict(neighbor_id => position[3]))
#     - Config(sat_id, elements, neighbors)  # 初始配置下发
#     - Shutdown()

using Sockets
using JSON

export CoordinatorLink, connect_coordinator, send_msg, recv_msg,
       PositionReport, IslEdgeReport, StepDone, RegisterMsg,
       TickMsg, NeighborPositionsMsg, ShutdownMsg,
       send_position, send_isl_report, send_step_done, recv_tick, recv_neighbor_positions

# ── 消息类型 ──

"""位置上报：告诉协调器本星当前位置"""
struct PositionReport
    type::String
    sat_id::Int
    position::Vector{Float64}
end
PositionReport(sat_id::Int, pos::AbstractVector) =
    PositionReport("position", sat_id, Float64.(pos))

"""ISL 边上报：告诉协调器本星的哪些 ISL 可用"""
struct IslEdgeReport
    type::String
    sat_id::Int
    edges::Vector{Tuple{Int,Bool,Float64}}  # (邻居id, 可用, 时延ms)
end
IslEdgeReport(sat_id::Int, edges::Vector) =
    IslEdgeReport("isl_report", sat_id, edges)

"""步进完成：告诉协调器本星完成了当前步"""
struct StepDone
    type::String
    sat_id::Int
    step::Int
end
StepDone(sat_id::Int, step::Int) = StepDone("step_done", sat_id, step)

"""注册：启动时告诉协调器本星的存在"""
struct RegisterMsg
    type::String
    sat_id::Int
    listen_port::Int
end
RegisterMsg(sat_id::Int, port::Int) = RegisterMsg("register", sat_id, port)

"""时间步进：协调器广播给所有卫星"""
struct TickMsg
    type::String
    step::Int
    t_sec::Float64
end

"""邻居位置：协调器下发的邻居位置表"""
struct NeighborPositionsMsg
    type::String
    positions::Dict{Int,Vector{Float64}}  # neighbor_id => position
end

"""关闭：协调器要求卫星退出"""
struct ShutdownMsg
    type::String
end

# ── TCP 连接管理 ──

"""
    CoordinatorLink

与协调器的 TCP 连接。
"""
mutable struct CoordinatorLink
    host::String
    port::Int
    socket::Union{TCPSocket,Nothing}
end

CoordinatorLink(host::String, port::Int) = CoordinatorLink(host, port, nothing)

"""连接协调器（带重试）"""
function connect_coordinator(link::CoordinatorLink; max_retries::Int=30, retry_interval::Float64=2.0)
    for attempt in 1:max_retries
        try
            link.socket = connect(link.host, link.port)
            return true
        catch e
            println("[comm] 连接协调器失败 (尝试 $attempt/$max_retries): ", e)
            sleep(retry_interval)
        end
    end
    error("无法连接协调器 $(link.host):$(link.port)（重试 $max_retries 次）")
end

# ── 消息序列化（长度头 + JSON）──

"""发送消息（4字节长度 + JSON 字符串）"""
function send_msg(sock::TCPSocket, msg)
    json_str = JSON.json(msg)
    data = codeunits(json_str)
    n = length(data)
    write(sock, UInt32(n))        # 4 字节长度头（网络字节序）
    write(sock, data)             # JSON 载荷
    flush(sock)
end

"""接收消息（4字节长度 + JSON 字符串），返回 Dict"""
function recv_msg(sock::TCPSocket)
    len_bytes = read(sock, 4)
    n = reinterpret(UInt32, len_bytes)[1]
    data = read(sock, n)
    return JSON.parse(String(data))
end

# ── 高层 API ──

"""上报位置"""
send_position(link::CoordinatorLink, sat_id::Int, pos::AbstractVector) =
    send_msg(link.socket, PositionReport(sat_id, pos))

"""上报 ISL 边评估结果"""
send_isl_report(link::CoordinatorLink, sat_id::Int, edges::Vector) =
    send_msg(link.socket, IslEdgeReport(sat_id, edges))

"""上报步进完成"""
send_step_done(link::CoordinatorLink, sat_id::Int, step::Int) =
    send_msg(link.socket, StepDone(sat_id, step))

"""接收 tick（时间步进指令），返回 (step, t_sec)"""
function recv_tick(link::CoordinatorLink)
    msg = recv_msg(link.socket)
    if msg["type"] == "tick"
        return (msg["step"], msg["t_sec"])
    elseif msg["type"] == "shutdown"
        return nothing  # 收到关闭指令
    end
    return recv_tick(link)  # 跳过非 tick 消息
end

"""接收邻居位置，返回 Dict{Int,Vector{Float64}}"""
function recv_neighbor_positions(link::CoordinatorLink)
    msg = recv_msg(link.socket)
    if msg["type"] == "neighbor_positions"
        return Dict{Int,Vector{Float64}}(
            parse(Int, k) => Float64.(v) for (k, v) in msg["positions"]
        )
    end
    return Dict{Int,Vector{Float64}}()  # 空字典兜底
end
