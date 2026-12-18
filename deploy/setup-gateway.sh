#!/usr/bin/env bash
# First installation only. Never source the template or export credentials.
set +x +a
set -euo pipefail
umask 077
export LC_ALL=C
unset CDPATH token front_key OPENM_METING_TOKEN OPENM_FRONT_KEY OPENM_METING_URL OPENM_METING_PROTOCOL
cd -- "$(dirname -- "$0")/.."
config=deploy/openm-gateway.env
die() { printf '停止：%s\n' "$*" >&2; exit 1; }
[[ -t 0 && -t 2 ]] || die '请在服务器交互终端执行，不接受管道输入。'
[[ $(uname -s) == Linux ]] || die '需要 Linux Docker 宿主机。'
[[ ! -e $config && ! -L $config ]] || die "已存在 $config，不覆盖；请参考 deploy/README.md。"
for tool in docker openssl ss curl stty; do
  command -v "$tool" >/dev/null || die "未找到 $tool。"
done

# Pin the local daemon and project. Ignore inherited Compose overrides.
daemon=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
[[ $daemon == unix:///* ]] || die '仅支持本机 Docker Unix socket。'
local_docker() {
  env -i PATH="$PATH" HOME="$HOME" DOCKER_HOST="$daemon" DOCKER_BUILDKIT=1 docker "$@"
}
gateway() {
  local_docker compose -p openm-gateway --env-file "$config" -f deploy/compose.gateway.yaml "$@"
}
check_free() {
  local ids ports
  ids=$(local_docker ps -aq --filter label=com.docker.compose.project=openm-gateway)
  [[ -z $ids ]] || die '已有 openm-gateway 项目容器，不会替换。'
  ids=$(local_docker ps -aq --filter 'name=^/openm-gateway[-_]gateway[-_]1$')
  [[ -z $ids ]] || die '存在同名容器，不会替换。'
  ports=$(ss -H -ltn 'sport = :8787')
  [[ -z $ports ]] || die 'TCP 8787 已被占用，不会停止已有服务。'
}
local_docker compose version >/dev/null || die '请安装 Docker Compose v2 或更新版插件。'
check_free

valid_endpoint() {
  local host port label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  if [[ $1 =~ ^https://([A-Za-z0-9.-]+)(:([1-9][0-9]{0,4}))?/api$ ]]; then
    host=${BASH_REMATCH[1]}
    port=${BASH_REMATCH[3]:-443}
    [[ ${#host} -le 253 && $host =~ ^$label(\.$label)*$ ]] || return 1
    if [[ $host =~ ^[0-9.]+$ ]]; then
      local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
      [[ $host =~ ^$octet(\.$octet){3}$ ]] || return 1
    fi
  elif [[ $1 =~ ^http://127\.0\.0\.1:([1-9][0-9]{0,4})/api$ ]]; then
    port=${BASH_REMATCH[1]}
  else
    return 1
  fi
  (( port <= 65535 ))
}
default=$(sed -n 's/^OPENM_METING_URL=//p' deploy/openm-gateway.env.example)
valid_endpoint "$default" || default=''
IFS= read -r -p "Meting 的完整 /api 地址${default:+ [$default]}: " endpoint
endpoint=${endpoint:-$default}
valid_endpoint "$endpoint" || die '仅接受 https://域名/api 或 http://127.0.0.1:端口/api。'
printf '请核对你管理的 Meting 上游：%s\n' "$endpoint"
read -r -p '确认向此服务器发送授权检查？[y/N] ' answer
[[ $answer == [yY] ]] || exit 0
(
  # Disable echo before displaying the prompt, even for instant paste.
  tty_state=$(stty -g)
  trap 'stty "$tty_state"' EXIT
  stty -echo
  IFS= read -r -s -p 'Meting API Token（输入不回显）: ' token
  stty "$tty_state"
  trap - EXIT
  printf '\n'
  # Single-quoted dotenv values keep $ and # literal. Reject ambiguous escaping.
  [[ $token =~ ^[!-~]+$ && $token != *"'"* && $token != *\\* ]] || die 'Token 为空或含不支持的字符。'
  front_key=$(openssl rand -hex 32)
  [[ $front_key =~ ^[0-9a-f]{64}$ && $front_key != "$token" ]] || die '前置密钥生成失败。'
  tmp=$(mktemp deploy/.openm-init.XXXXXXXX.env)
  trap 'rm -f -- "$tmp"' EXIT
  printf "OPENM_METING_PROTOCOL=meting-v3\nOPENM_METING_URL='%s'\nOPENM_METING_TOKEN='%s'\nOPENM_FRONT_KEY='%s'\n" \
    "$endpoint" "$token" "$front_key" > "$tmp"
  ln -T -- "$tmp" "$config" || die "无法安全创建 $config。"
)
printf '已创建 %s（600）。如需重试，请使用 deploy/README.md 中的手动步骤。\n' "$config"
gateway config --quiet >/dev/null 2>&1 || die 'Compose 配置校验失败。'
gateway build gateway
gateway run --rm --no-deps -T gateway --check-meting || die 'Meting 检查失败，未启动常驻适配器。'
printf '仅验证了 Meting 管理接口，尚未验证设备、账户会话或歌曲播放。\n'
read -r -p '是否启动本地适配器 127.0.0.1:8787？[y/N] ' answer
[[ $answer == [yY] ]] || exit 0
check_free
gateway up -d --no-build --no-recreate gateway
for attempt in {1..10}; do
  code=$(curl -q --noproxy '*' -s --max-time 2 -o /dev/null -w '%{http_code}' \
    'http://127.0.0.1:8787/api?server=kugou&type=search&id=check') || code=''
  if [[ $code == 401 && -n $(gateway ps --status running -q gateway) ]]; then
    printf '适配器正在运行，未授权请求被拒绝（401）。保持 HTTPS 前置入口默认关闭，待会话验证接入。\n'
    exit 0
  fi
  sleep 1
done
die '未通过本机拒绝检查。请检查 gateway 容器状态，暂勿对外开放。'
