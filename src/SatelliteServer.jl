# =============================================================================
# SatelliteServer — 独立卫星服务器（每颗卫星一个进程）
# =============================================================================
#
# 这是一个完全独立的项目，可以直接 `git clone && julia --project=. -e 'using Pkg; Pkg.instantiate()'` 安装运行。
# 不依赖 SatelliteSimJulia 仓库——foundation/orbit/link/topology 代码已完全复制。
#
# 架构：
#   - foundation/：物理常量、坐标系、类型（复制自 SatelliteSimFoundation）
#   - orbit/：轨道传播器（复制 + 改造为单星版）
#   - link/：链路评估（复制自 SatelliteSimLink，裁剪批量版）
#   - topology/：静态拓扑邻居计算（复制自 SatelliteSimNet）
#   - server/：服务器主体 + 通信层 + 配置（新增）
#
# 部署：K8s StatefulSet，每星一 Pod，ordinal = 轨道槽位。

module SatelliteServer

using LinearAlgebra
using Dates
using Sockets
using TOML
using Printf
using JSON

# ── foundation（物理基础，作为子模块 include）──
include("foundation/SatelliteSimFoundation.jl")
using .SatelliteSimFoundation

# ── orbit（轨道传播，单星版）──
include("orbit/orbit_types.jl")
include("orbit/propagator_two_body.jl")
include("orbit/walker.jl")

# ── link（链路评估）──
include("link/geometry.jl")
include("link/constraints.jl")
include("link/evaluator.jl")

# ── topology（静态拓扑邻居计算）──
include("topology/abstract.jl")
include("topology/grid_plus.jl")
include("topology/honeycomb.jl")
include("topology/spiral.jl")
include("topology/ring.jl")
include("topology/tshape.jl")
include("topology/mesh.jl")

# ── server（服务器主体 + 通信 + 配置，新增）──
include("server/config.jl")
include("server/comm.jl")
include("server/server.jl")

# ── coordinator（协调器，控制中心）──
include("server/coordinator.jl")

# ── 导出关键符号（让 using SatelliteServer 后可直接用）──
export SatelliteConfig, load_config, sat_id_from_hostname,
       SatelliteServerState, run_server, init_satellite, step_satellite,
       CoordinatorLink, connect_coordinator, send_msg, recv_msg,
       CoordinatorState, run_coordinator,
       TwoBodyPropagator, J2Propagator, J4Propagator,
       generate_walker_delta,
       propagate_to_ecef, propagate_to_ecef_with_vel,
       evaluate_isl, evaluate_gsl,
       GridPlusStrategy, HoneycombStrategy, SpiralStrategy,
       RingStrategy, TShapeStrategy, MeshStrategy,
       isl_neighbors, generate_topology,
       PhysicalConstraints, LEO_DEFAULTS,
       distance_km, has_los,
       WalkerConstellationConfig

end # module
