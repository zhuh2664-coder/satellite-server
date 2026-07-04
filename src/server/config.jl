# ===== 卫星服务器配置（从环境变量/TOML/协调器下发读取）=====
#
# 每颗卫星启动时需要知道：
#   - 自己的 sat_id（对应 StatefulSet ordinal + 1）
#   - 星座参数（T, P, F, alt_km, inc_deg）—— 用于算自己的轨道根数
#   - 拓扑策略 + 物理约束
#   - 协调器地址（用于通信）
#
# K8s 部署时：sat_id 从 Pod hostname（satellite-N）提取，其余从 ConfigMap 挂载的 TOML 读。

export SatelliteConfig, load_config, sat_id_from_hostname

"""
    SatelliteConfig

卫星服务器的启动配置。

# 字段
- `sat_id::Int`: 卫星编号（1-based，对应轨道槽位）
- `T::Int`: 星座总卫星数
- `P::Int`: 轨道面数
- `F::Int`: 相位因子
- `alt_km::Float64`: 轨道高度
- `inc_deg::Float64`: 轨道倾角
- `topology::Symbol`: 拓扑策略（:grid_plus/:honeycomb/:spiral/:ring/:tshape/:mesh）
- `constraints_preset::Symbol`: 物理约束预设（:leo/:kuiper/:meo/:geo）
- `coordinator_host::String`: 协调器地址
- `coordinator_port::Int`: 协调器端口
- `listen_port::Int`: 本卫星监听端口
- `step_s::Float64`: 仿真步长（秒）
- `total_s::Float64`: 仿真总时长（秒）
"""
Base.@kwdef struct SatelliteConfig
    sat_id::Int = 1
    T::Int = 66
    P::Int = 6
    F::Int = 2
    alt_km::Float64 = 550.0
    inc_deg::Float64 = 53.0
    topology::Symbol = :grid_plus
    constraints_preset::Symbol = :leo
    coordinator_host::String = "coordinator"
    coordinator_port::Int = 9999
    listen_port::Int = 0          # 0 = 自动分配
    step_s::Float64 = 60.0
    total_s::Float64 = 5740.0     # ~一个轨道周期
end

"""
    sat_id_from_hostname() -> Int

从 Pod hostname 提取卫星 id。
K8s StatefulSet Pod hostname 格式：satellite-N（N 是 0-based ordinal）。
返回 1-based sat_id。
"""
function sat_id_from_hostname()::Int
    hostname = gethostname()
    # 匹配 satellite-N 格式
    m = match(r"satellite-(\d+)", hostname)
    if m !== nothing
        return parse(Int, m.captures[1]) + 1  # 0-based → 1-based
    end
    # 兜底：从环境变量 SAT_ID 读
    env_id = get(ENV, "SAT_ID", nothing)
    env_id !== nothing && return parse(Int, env_id)
    # 默认 1
    return 1
end

"""
    load_config(toml_path::String) -> SatelliteConfig

从 TOML 配置文件加载卫星配置。
环境变量优先于 TOML（K8s ConfigMap 注入 env）。

# TOML 格式示例（config/satellite.toml）：
```toml
[constellation]
T = 66
P = 6
F = 2
alt_km = 550.0
inc_deg = 53.0

[network]
topology = "grid_plus"
coordinator_host = "coordinator"
coordinator_port = 9999

[simulation]
step_s = 60.0
total_s = 5740.0
```
"""
function load_config(toml_path::String="config/satellite.toml")::SatelliteConfig
    # 默认值
    kw = Dict{Symbol,Any}(
        :sat_id => sat_id_from_hostname(),
    )

    # 从 TOML 读（如果文件存在）
    if isfile(toml_path)
        toml = TOML.parsefile(toml_path)
        haskey(toml, "constellation") && merge!(kw, Dict(
            :T => Int(toml["constellation"]["T"]),
            :P => Int(toml["constellation"]["P"]),
            :F => Int(toml["constellation"]["F"]),
            :alt_km => Float64(toml["constellation"]["alt_km"]),
            :inc_deg => Float64(toml["constellation"]["inc_deg"]),
        ))
        haskey(toml, "network") && merge!(kw, Dict(
            :topology => Symbol(get(toml["network"], "topology", "grid_plus")),
            :coordinator_host => String(get(toml["network"], "coordinator_host", "coordinator")),
            :coordinator_port => Int(get(toml["network"], "coordinator_port", 9999)),
        ))
        haskey(toml, "simulation") && merge!(kw, Dict(
            :step_s => Float64(get(toml["simulation"], "step_s", 60.0)),
            :total_s => Float64(get(toml["simulation"], "total_s", 5740.0)),
        ))
    end

    # 环境变量优先（K8s ConfigMap/envSpec 注入）
    for (env_key, field, type) in [
        ("SAT_ID", :sat_id, Int),
        ("CONSTELLATION_T", :T, Int),
        ("CONSTELLATION_P", :P, Int),
        ("CONSTELLATION_F", :F, Int),
        ("ALT_KM", :alt_km, Float64),
        ("INC_DEG", :inc_deg, Float64),
        ("STEP_S", :step_s, Float64),
        ("TOTAL_S", :total_s, Float64),
        ("COORDINATOR_HOST", :coordinator_host, String),
        ("COORDINATOR_PORT", :coordinator_port, Int),
    ]
        env_val = get(ENV, env_key, nothing)
        env_val !== nothing && (kw[field] = type == Int ? parse(Int, env_val) :
                                type == Float64 ? parse(Float64, env_val) : env_val)
    end

    return SatelliteConfig(; kw...)
end
