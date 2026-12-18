# 在 Linux 上部署 OpenM 适配器

适用于已有 Meting 服务、同机有可信 HTTPS 前置入口的 Linux 主机。**适配器不创建 OpenMusic 登录会话**。若只有 Meting，可以先启动适配器验证拒绝路径；在设备和有效账户会话验证就绪前，保持 Caddy 的 `openm_disabled`，不要公开转发 8787。

## 首次安装：已有 Docker 版 Meting

在 **Linux Docker 宿主机**上解压部署包并进入解压目录，不要在 Meting 容器里执行。需要本机 Docker Engine、Compose v2 或更新版插件、BuildKit、Bash、OpenSSL、`ss`、`curl` 和 GNU coreutils。用交互式终端运行：

```sh
bash deploy/setup-gateway.sh
```

1. 确认地址属于你管理的 Meting。可以用完整 HTTPS `/api`，或者在同一台主机已映射端口时使用 `http://127.0.0.1:实际端口/api`。后者避免经过外部反代，不需要对公网开放管理路径。
2. 核对后输入 `y`，再粘贴 Meting API Token（不会回显）。脚本生成独立随机前置密钥，创建权限为 600 的 `deploy/openm-gateway.env`，拒绝覆盖已有文件。不要上传该文件或将它复制给 Caddy。
3. 脚本构建独立的 `openm-gateway` 服务，先用一次性容器执行 `--check-meting`。出现 `METING_CHECK_OK` 仅表示上游接受了签名预检，不代表已验证酷狗播放权限。输入 `y` 才会启动只监听本机的适配器，默认不启动；原有 Meting 不会被重建。
4. 预检失败时不启动常驻适配器。若配置已生成，请在服务器上编辑该文件，然后用下方第 2 节重试，无须再运行首次安装脚本。遇到 401/403 先查 Token、系统时间与反向代理请求头；若管理路径被反代拦截，改用同机私有端口，不要将管理接口对外放开。

已完成首次安装可跳至第 3 节。以下是同等的手动配置、重试与维护命令。

## 1. 手动准备配置

需要 Linux Docker Engine、BuildKit 和 Docker Compose。若使用独立部署包，先解压并进入含 `bin/`、`deploy/` 的目录。以下命令在该目录或完整项目根目录执行：

```sh
umask 077
cp -n deploy/openm-gateway.env.example deploy/openm-gateway.env
chmod 600 deploy/openm-gateway.env
```

用服务器上的编辑器填写 `deploy/openm-gateway.env`。Compose 仅向适配器传递以下四项，空值会阻止启动：

| 变量 | 填写内容 |
| --- | --- |
| `OPENM_METING_URL` | Meting 的完整 HTTPS 接口地址，路径为 `/api`，不是文档首页。若与适配器同机且仅本机可用，可用 `http://127.0.0.1:3000/api`，按实际端口调整。 |
| `OPENM_METING_PROTOCOL` | Meting 3.4.13 填 `meting-v3`。 |
| `OPENM_METING_TOKEN` | Meting 管理端签发的授权凭据，仅适配器使用。 |
| `OPENM_FRONT_KEY` | 独立随机密钥，至少 32 位，仅适配器与前置入口共享。 |

核对 `OPENM_METING_URL` 确实是你控制的上游，再填写凭据。可在服务器上用 `openssl rand -hex 32` 生成独立的前置密钥，勿复用上游 Token。Compose 会优先使用同名 Shell 环境变量，请先清除旧值。变量值若含 `$` 或 `#`，使用单引号包围，防止被插值或截断。不要将文件打包、提交或发给客户端。Docker 管理员可读取容器环境；校验只用 `config --quiet`，不要公开配置展开结果。

## 2. 启动与检查

```sh
unset OPENM_METING_URL OPENM_METING_PROTOCOL OPENM_METING_TOKEN OPENM_FRONT_KEY
gateway() {
  docker compose --env-file deploy/openm-gateway.env -f deploy/compose.gateway.yaml "$@"
}
if gateway config --quiet && gateway build gateway &&
   gateway run --rm --no-deps -T gateway --check-meting &&
   gateway up -d --no-build gateway; then
  gateway ps
  curl -q --noproxy '*' -sS --max-time 5 -o /dev/null -w 'HTTP %{http_code}\n' \
    'http://127.0.0.1:8787/api?server=kugou&type=search&id=check'
fi
```

预期返回 **HTTP 401**：请求未经过会话验证，不能转发至 Meting。此检查不验证上游授权。若连接失败，检查 `gateway logs --tail 30 gateway` 及宿主机的 8787 端口占用。若未验证请求返回 200，应立即执行 `gateway stop` 并排查。

容器使用宿主机网络，Dart 只监听 `127.0.0.1:8787`，不另设端口映射。运行镜像按 [Dart 官方 AOT 模式](https://hub.docker.com/_/dart) 构建，不含 Flutter 或构建 SDK。只需将 `bin/openm_gateway.dart`、本目录的部署文件与 `gateway/pubspec.yaml`、`gateway/pubspec.lock` 按原目录结构拷到服务器；环境文件在服务器单独创建。

## 3. 接入与撤回

按[网关部署与验收](../docs/gateway.md)为宿主机 Caddy 单独配置前置密钥和私网监听信息，接入设备与有效会话验证服务。不要让 Caddy 读取适配器的环境文件。验证通过后，手机填写**前置入口**的 HTTPS 地址，而非 Meting 上游地址或 `127.0.0.1`。

修改环境文件后，重新执行第 2 节的预检与启动命令。停用时先将前置入口切回默认拒绝并重新加载，再执行 `gateway stop`。以上操作仅针对适配器，不管理 Meting。
