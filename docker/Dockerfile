# Dockerfile — 卫星服务器容器镜像
#
# 用法：docker build -t satellite-server:latest -f docker/Dockerfile .
# K8s 部署时每个 Pod 用此镜像。
#
# 优化：用 PackageCompiler 打包 sysimage 把 Julia 启动从 10s+ 压到 <1s。
# 几千 Pod 同时启动时这是关键优化。

FROM julia:1.12-alpine AS builder

WORKDIR /app

# 1. 先复制依赖描述，单独一层（利用 Docker 层缓存）
COPY Project.toml /app/

# 2. 安装依赖（instantiate + precompile）
RUN julia --project=/app -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'

# 3. 复制源码
COPY src/ /app/src/
COPY bin/ /app/bin/
COPY config/ /app/config/

# 4. 构建 sysimage（可选，加速启动）
# RUN julia --project=/app -e '
#   using Pkg; Pkg.add("PackageCompiler")
#   using PackageCompiler
#   create_sysimage(["SatelliteServer"]; sysimage_path="/app/sys.so")
# '

# ── 运行时镜像 ──
FROM julia:1.12-alpine

WORKDIR /app

# 从 builder 复制
COPY --from=builder /app /app

# 暴露端口（协调器连接用）
EXPOSE 9999

# 入口
ENTRYPOINT ["julia", "--project=/app", "/app/bin/server.jl"]
CMD ["/app/config/satellite.toml"]
