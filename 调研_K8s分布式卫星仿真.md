# 调研报告：K8s 大规模分布式卫星网络仿真

> 创建于 2026-07-03。验证"每星一 Pod + StatefulSet"是否为业界做法。

## 一句话结论

"每星一 Pod + StatefulSet"在 K8s 工程层面是正确且可辩护的（KNE/Stargaze 背书），但不是卫星仿真社区的主流——该社区的大规模前沿正在用流级/eBPF 绕过容器。建议用它做"数百星 + 重载荷"的高保真数字孪生，但必须明确知晓它在万星级会触及 netns 与单集群双重天花板。

## A. 真实案例

### A1. 直接用 K8s 做 LEO/卫星仿真
| 项目 | 编排 | 单星映射 | 来源 |
|---|---|---|---|
| Stargaze (CPSIoTSec'22) | K8s + KVM | 每设备一 VM | [GitHub](https://github.com/patrickkon/Stargaze) |
| KubeSpace (2026) | K8s | 容器化载荷编排 | [arXiv](https://arxiv.org/abs/2601.21383) |
| DLR 数字孪生 (SpaceOps'25) | K8s | 星座孪生服务 | [PDF](https://elib.dlr.de/222446/) |

### A2. 通用网络仿真 K8s（可迁移）
| 项目 | 单节点映射 | 来源 |
|---|---|---|
| KNE (Google/OpenConfig) | 每网络节点一 Pod (StatefulSet) | [GitHub](https://github.com/openconfig/kne) |
| k8s-topo + meshnet | pod-per-node 复刻拓扑 | [GitHub](https://github.com/networkop/k8s-topo) |

### A3. 卫星仿真但未用 K8s（对照）
| 项目 | 编排 | 规模 | 理由 |
|---|---|---|---|
| StarryNet (NSDI'23) | Docker Swarm | 全 Starlink | Swarm 更轻 |
| OpenSN (APNet'24) | 裸 Docker | 4408 星 | 追求轻量 |
| Celestial (Middleware'22) | Firecracker microVM | LEO 边缘 | 极快启动 |
| LEOCraft (ATC'25) | 纯进程内流级 | 8.3 万星 | 容器开销不可持续 |
| SplitNN (APNet'25) | 单机拆分 | 1 万节点 | netns 开销 |
| bLEO (CN'26) | eBPF | 大规模 | 容器无法高效扩展 |

## B. 关键发现

### B1. StatefulSet 是正确的 K8s 原语
KNE/k8s-topo 都用 StatefulSet 跑网络节点，是网络仿真领域的事实标准。稳定序号身份 + Headless Service + 有序启动，比 Deployment 更适合"每实体一 Pod"。

### B2. 卫星仿真社区没转向 K8s
StarryNet/OpenSN 后续（LEOCraft/SplitNN/bLEO）全部绕过容器，转向流级/eBPF。理由：每节点一容器的内核开销在大规模不可持续。

### B3. 规模天花板
- K8s 单集群官方上限：5000 节点 / 15 万 Pod
- OpenAI 真实经验：2500 节点踩坑（etcd/API server）
- netns 开销：SplitNN 证明数千节点时内核爆炸
- LEOCraft 流级：8.3 万星（容器永远到不了）

## C. 对我们方案的验证

### C1. K8s 原语选择（StatefulSet + Headless Service）—— ✅ 正确
KNE/k8s-topo/Stargaze 背书。

### C2. 每星一 Pod 映射 —— ⚠️ 有条件成立
成立：数百星 + 每星跑重载荷（完整软件栈）。
不成立：万星级纯网络仿真（容器开销不可持续）。

### C3. 三条路线
- 路线 A（当前）：全 K8s pod-per-satellite。适合数百星 + 重载荷。
- 路线 B（推荐大规模）：混合——少量代表性卫星用 Pod（保真），大量用流级/eBPF（背景）。DLR 数字孪生思路。
- 路线 C（万星级纯网络）：绕过 K8s，用 LEOCraft/SplitNN。K8s 只编排仿真器进程本身。

## D. Julia + K8s 可行性
- JuliaHub（生产级 SaaS）证明 Julia 云上规模化商业可行
- JuliaCon 2021 有 K8s-native Julia 演讲
- Kuber.jl 可操作 K8s API
- 社区承认文档不足——先跑几十 worker 的 PoC

## E. 参考链接
（详见调研员完整报告，全部可验证）
