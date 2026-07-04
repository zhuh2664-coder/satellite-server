# ===== 探索点 6 基准：邻居位置下发策略 :topo vs :broadcast =====
#
# 不依赖真实网络，纯计算两种模式下每轮下发的字节量。
# :topo（候选 A）：每星只收其拓扑邻居位置（grid_plus 每星 4 邻居）
# :broadcast（候选 B）：每星收全部位置

using Pkg
Pkg.activate(dirname(dirname(@__FILE__)))
using SatelliteServer
using SatelliteServer: GridPlusStrategy, isl_neighbors
using JSON
using BenchmarkTools
using Printf

const T = 66
const P = 6

# 模拟位置表：每星一个 3-Float64 位置
positions = Dict(i => [1000.0 * i, 2000.0 * i, 3000.0 * i] for i in 1:T)

# 拓扑邻居（grid_plus）
strategy = GridPlusStrategy()
topo_neighbors = Dict(i => isl_neighbors(strategy, i, T, P) for i in 1:T)

# 每星平均邻居数（grid_plus 应为 4）
avg_neighbors = sum(length(v) for v in values(topo_neighbors)) / T

# 计算两种模式每轮总下发字节
function bytes_per_round_topo()
    total = 0
    for sat_id in 1:T
        neighbors = topo_neighbors[sat_id]
        sub = Dict(nid => positions[nid] for nid in neighbors)
        msg = Dict("type" => "neighbor_positions", "positions" => sub)
        total += length(codeunits(JSON.json(msg)))
    end
    total
end

function bytes_per_round_broadcast()
    total = 0
    msg = Dict("type" => "neighbor_positions", "positions" => positions)
    per_msg = length(codeunits(JSON.json(msg)))
    total = per_msg * T  # 每星都发全量
    total
end

println("=" ^ 60)
println("探索点 6：邻居位置下发策略")
println("=" ^ 60)
@printf("规模: %d 星 grid_plus, 平均邻居 %.1f\n\n", T, avg_neighbors)

b_topo = bytes_per_round_topo()
b_bc = bytes_per_round_broadcast()

println("─" ^ 50)
println("【每轮下发总字节】")
println("─" ^ 50)
@printf(":topo      (按拓扑邻居): %d bytes/轮  (%.1f KB)\n", b_topo, b_topo/1024)
@printf(":broadcast (全量广播):   %d bytes/轮  (%.1f KB)\n", b_bc, b_bc/1024)
@printf("比 broadcast/topo: %.1fx（broadcast 多发 %.0f%%）\n\n",
        b_bc / b_topo, (b_bc / b_topo - 1) * 100)

# 序列化性能基准
println("─" ^ 50)
println("【序列化性能】每轮构造消息耗时")
println("─" ^ 50)

bm_topo = @benchmark begin
    for sat_id in 1:$T
        neighbors = $topo_neighbors[sat_id]
        sub = Dict(nid => $positions[nid] for nid in neighbors)
        msg = Dict("type" => "neighbor_positions", "positions" => sub)
        JSON.json(msg)
    end
end

bm_bc = @benchmark begin
    msg = Dict("type" => "neighbor_positions", "positions" => $positions)
    for _ in 1:$T
        JSON.json(msg)
    end
end

@printf(":topo:      %.1f μs\n", median(bm_topo).time / 1000)
@printf(":broadcast: %.1f μs\n", median(bm_bc).time / 1000)
@printf("比 broadcast/topo: %.2fx\n\n", median(bm_bc).time / median(bm_topo).time)

println("=" ^ 60)
println("【结论】")
println("=" ^ 60)
println(":topo 带宽优势: 每轮少发 $(round((b_bc-b_topo)/1024, digits=1)) KB ($(round((1-b_topo/b_bc)*100, digits=1))%)")
println("规模放大: T=1584(Starlink)时 broadcast 每轮 ~$(round(1584*b_bc/T/1024/1024, digits=1)) MB vs topo ~$(round(1584*b_topo/T/1024, digits=1)) KB")
println()
println("决策考量：")
println("  :topo      — 带宽优，与卫星侧 isl_neighbors 设计一致（卫星只评估已知邻居）")
println("  :broadcast — 实现简，但 T 大时带宽爆炸（O(N²) 位置 × N 星）")
println("  → 选 :topo（匹配现有协议设计，卫星侧 recv_neighbor_positions 已按邻居过滤）")
