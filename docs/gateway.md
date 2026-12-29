# 授权音源网关

OpenM 的本地音乐无需任何服务。本页只涉及可选的在线功能；没有真实上游地址、授权和会话配置时，可继续使用本地播放器。

## 选择接入方式

| 方式 | 应用里填写 | 服务端前提 |
| --- | --- | --- |
| 已有兼容网关 | 完整的 HTTPS JSON 接口地址，例如 `https://music.example.org/api` | 网关按下述协议返回已获授权、可直接读取的资源。 |
| OpenMusic-Meting-API 适配器 | 可信前置入口的 HTTPS `/api` 地址 | 自己管理的授权上游、本仓库的 Dart 适配器、现有设备与有效账户会话验证服务。 |

客户端没有 OpenM 登录页，不发送平台密钥、自定义私密认证头或本地曲库。网关会收到主动提交的关键词、来源和资源编号。不要把上游 API Token 放在应用地址中。客户端只接受 HTTPS，拒绝用户名密码、查询参数和片段。

## 客户端协议

直连 Meting 和「使用 OpenM JSON 接口」都由服务端聚合搜索。客户端不选择或提交默认音源，搜索结果逐首显示来源。直连模式还可从同一接口的播放链接识别来源。

### 聚合搜索

聚合搜索请求为 `GET /api?type=search&id=<关键词>`，不携带 `server` 参数。响应使用 UTF-8 JSON，允许外层 `{"data": ...}` 包装。每条记录必须提供来源字段 `source`；为兼容旧网关也接受 `server`。来源只能是 `netease`、`tencent`、`qishui`、`kugou` 之一。

```json
[{"id":"42","source":"netease","name":"晨光","artist":["歌手"],"durationMs":185000,"artworkId":"cover-42","lyricId":"lyric-42"}]
```

自带网关对一次聚合搜索并行请求四个上游音源，占用 4 个并发名额。每个来源按歌曲编号去重，按来源轮流取歌，最多返回 100 首。部分来源失败时仍返回其他有效结果；没有可用结果且发生错误时返回错误状态。仍兼容旧客户端带 `server` 的单源搜索。直连第三方接口需要其自身支持无 `server` 搜索。

全部查询成功但无结果返回 `[]`。客户端按每条记录的 `source`/`server` 显示实际音源，并在后续播放、歌词和封面请求中沿用该歌曲来源；聚合结果不应假定所有歌曲属于同一来源。

### 单曲资源

播放、歌词和封面请求仍带歌曲实际来源：`GET /api?server=<来源>&type=<类型>&id=<内容>`。四个来源为 `netease`、`tencent`、`qishui`、`kugou`。客户端会编码参数，响应使用 UTF-8 JSON；允许外层 `{"data": ...}` 包装。

| 类型 | `id` | 响应示例 |
| --- | --- | --- |
| `url` | 歌曲 ID | `{"url":"https://media.example.org/42.m4a","durationMs":185000}` |
| `lyrics` | `lyricId`，缺省为歌曲 ID | `{"lyrics":"[00:01.20]第一句\n[00:03.00]第二句"}` |
| `pic` | `artworkId`，缺省为歌曲 ID | `{"url":"https://media.example.org/cover.jpg"}` |

缺少歌词返回 `{"lyrics":""}`，缺少封面可返回 `{"url":null}` 或 `{"url":""}`。响应标记 `success: false` 时不使用其中的数据；不要把资源 URL 放在歌词文本中。时长优先使用毫秒的 `durationMs`；其他兼容字段见[旧版 OpenM JSON 接口](guide.md#兼容模式旧版-openm-json-接口)。

搜索结果的曲目编号依次取 `id`、`songId`、`mid`、`hash`，封面和歌词编号兼容 `pic_id`、`lyric_id`。只能用稳定编号，不接受空值、控制字符、超过 512 字节（UTF-8）的值、以 `//` 开头或含 `://` 的地址。无效字段会尝试下一个别名，没有有效曲目编号的记录会被过滤。适配器的单曲资源请求必须恰好各带一个 `server`、`type` 和 `id`，不带请求体；搜索关键词也限 512 字节。

客户端网关请求限时 12 秒、响应上限 1 MiB；音频下载单文件上限 512 MiB，连接和流空闲超时 30 秒。封面上限 2 MiB，只保存在内存；重启离线时回退到占位图。完成的音频缓存、歌单和已保存歌词可离线使用。

## Meting 适配器的信任边界

请求路径为：

```text
OpenM → 私网 HTTPS 入口 → 设备/会话验证服务
                         ↓ 验证后的账户
                    127.0.0.1:8787 → 已授权的 Meting /api
```

[适配器](../bin/openm_gateway.dart) 只监听 `127.0.0.1:8787`，只接受 loopback 请求。它要求单个 `X-OpenM-Key` 和 `X-OpenM-Account`，校验共享密钥后，使用账户、时间、随机 nonce 和 HMAC 为上游生成 `purpose: account` 断言。它不创建上游会话，也不让未授权账户获得内容权限。

`X-OpenM-Account` 必须是入口验证过的当前 OpenMusic 账户。固定 `personal`、任意账户 ID 或上游 API Token 都不能代替已登录会话。客户端无登录页并不意味着服务端可以省略身份验证。

模板约定的外部验证服务为 `127.0.0.1:8790/verify-openm`，本仓库没有实现这个服务。只有已具备下列能力的入口才能启用代理：

- 只接受本机前置入口请求，根据已认证 VPN 设备身份及已有有效 OpenMusic 会话绑定确定账户。
- 每次校验会话过期、注销、撤销、内容权限及限额；失败返回非 2xx，不签发账户。
- 成功返回 2xx 和单个 `X-OpenM-Account`。原生 Meting 3.4.13 接受的是已验证 OpenMusic 账户的内部 ID（`acct_` 后接 16–64 个 ASCII 字母、数字、下划线或连字符），不是管理员名称或酷狗昵称。传统 JSON 适配模式保留原有的 1–128 字符规则。
- `X-OpenM-Device-IP` 来自前置入口观察到的连接地址，并由受控 VPN 的设备注册与会话绑定解析。普通 LAN IP、共享 NAT、客户端自报头或任意转发地址都不足以单独认证。

若入口经过另一个代理，应由部署者先建立可信代理边界，不能直接沿用示例的连接地址。没有这种可信绑定时，保持默认拒绝，使用另一兼容网关或本地音乐。

## 对接 Meting 3.4.13

只部署了 Meting 时，先按 [Linux Docker 部署](../deploy/README.md)准备适配器。上游域名的根路径是 HTML 说明页，`/api` 才是**服务端**接口。匿名搜索收到 `401 OPENMUSIC_AUTH_REQUIRED` 说明请求到达了授权层，不代表曲库为空或服务器离线。不要把上游地址或凭据直接填进手机。

根据[上游授权约定](https://github.com/qq01-hub/OpenMusic-Meting-API/blob/main/docs/OPENMUSIC_AUTH.md)，仅有 Meting 管理后台登录或 API Token 不会创建 OpenMusic 账户会话。先准备真实账户和设备验证入口，再启用代理；未获得合法会话的请求不签名、不重试。若同机部署可直接走回环地址，不必新增公网端口。

首次安装可在服务器执行 [交互安装脚本](../deploy/setup-gateway.sh)。参照[上游 Docker 配对流程](https://github.com/qq01-hub/openmusic/blob/main/server/configureMeting.js)，`--check-meting` 是单独的服务端命令：仅检查配置的同源 `GET /admin/check`，不监听端口，不返回上游正文，不跟随跳转。它使用专用的系统健康检查身份，不会转发到音乐接口。只接受 HTTP 200 且 JSON 的 `success` 为布尔值 `true`，否则非零退出。此检查既不创建用户会话，也不能验证酷狗或其他平台的资源权限。业务请求始终使用当前已验证用户的账户断言，缺少账户时不回退。

`OPENM_METING_PROTOCOL=meting-v3` 仅改变适配器访问上游的方式，手机协议不变。行为对照 [3.4.13 路由源码](https://github.com/qq01-hub/OpenMusic-Meting-API/blob/e2861d350bfb85cc331cf3e281a85edf0fab70e5/src/service/api.js)与同版本的各平台转换代码：

| 客户端请求 | 适配器处理 |
| --- | --- |
| `search` | 优先采用明确的资源编号；没有编号时从 `url`、`pic`、`lrc` 的同源 `/api` 链接或根相对路径提取唯一匹配的来源、类型及 ID。不请求这些链接。若非空列表完全无法提取 ID，返回 502 而不是空结果。 |
| `lyrics` | 先改写为 `lrc` 再计算签名。将限长的 UTF-8 纯文本转换为 JSON 歌词，不把媒体 URL 当歌词。 |
| `pic` | 只对封面接受 302，校验单一 HTTPS Location 后返回 JSON；不会跟随跳转或把上游认证头发给图片站。404 视为无封面。 |
| `url` | 重新签名请求 JSON，不使用搜索链接里的 `redirect=1`。仅返回可直读的 HTTPS 地址；需额外授权的汽水流仍返回 424。 |

显式时长字段优先。3.4.13 搜索的 `duration` 在网易云、QQ 按毫秒，汽水、酷狗按秒归一化。取链时网易云、QQ、汽水按毫秒；酷狗取链的裸时长缺乏可靠单位，保留搜索时长，最终以播放器解码结果为准。代理应正确传递上游 Host 和协议，否则生成的二次链接可能无法通过同源检查。

## 配置与启动

配置模板：[环境变量](../deploy/openm-gateway.env.example)、[Caddy](../deploy/Caddyfile.example)。模板没有可用凭据，Dart 和 Caddy 都不会自动加载 `.env` 文件。使用自己的进程管理器注入变量；不要把填好的密钥文件提交到版本库。

| 环境变量 | 用途 |
| --- | --- |
| `OPENM_METING_URL` | 已获授权的上游 `/api`，必须是 HTTPS；仅同机 `http://127.0.0.1:<端口>/api` 例外。不得含用户信息、查询参数或片段。 |
| `OPENM_METING_PROTOCOL` | 原生 Meting 3.4.13 选 `meting-v3`；历史 JSON 模式为 `openm-json`。直接运行 Dart 未设置时保留历史模式，Compose 要求显式填写。其他值拒绝启动。 |
| `OPENM_METING_TOKEN` | 上游管理员提供的 API Token，非空、无空格的可打印 ASCII。 |
| `OPENM_FRONT_KEY` | 前置入口与适配器共享的独立随机密钥，至少 32 字符，不能与 Token 相同。可用 `openssl rand -hex 32` 在自己的环境生成。 |
| `OPENM_PRIVATE_HOST` | Caddy 的私网 DNS 名，缺省 `music.internal`。 |
| `OPENM_PRIVATE_BIND` | Caddy 监听地址，缺省 `127.0.0.1`；只在认证入口就绪后改为受控私网接口地址。 |

直接运行源码时，在项目根目录完成依赖安装。只向 Dart 进程注入前三项 Meting 变量及 `OPENM_FRONT_KEY`；Caddy 使用最后三项，**不应接收上游 Token**。启动适配器：

```sh
dart bin/openm_gateway.dart
```

缺少或无效的配置会在绑定端口前失败。不要将适配器的 8787 端口暴露到公网或转发给设备。适配器最多并行 8 个上游请求、总超时 10 秒、响应上限 1 MiB，不跟随重定向，不透传客户端提供的上游授权或断言头。日志仅输出失败状态码，不输出关键词、账户或凭据。

Caddy 模板默认只绑定 loopback，`/api` 返回 JSON 503，其余路径返回 404；填写环境变量也不会自动开放代理。先在本机检查默认配置：

```sh
caddy validate --adapter caddyfile --config deploy/Caddyfile.example
```

已有验证服务就绪后，复制配置，**只改副本**中 `import openm_disabled` 为 `import openm_authenticated`。配置私网 DNS、监听接口和防火墙后再次校验。该片段先删除客户端身份与授权头，通过 `forward_auth` 取得验证后的账户，再向本机适配器注入服务端密钥。要停用，切回 `openm_disabled` 并重新加载配置。

```sh
cp -n deploy/Caddyfile.example deploy/Caddyfile
# 修改副本中的 import 后执行：
caddy validate --adapter caddyfile --config deploy/Caddyfile
```

模板使用内部 TLS，`skip_install_trust` 禁止自动向系统安装信任根。设备需正常信任内部 CA 的公共根证书，私钥留在服务端；不要关闭客户端证书验证。配置校验不等于部署，也不代表验证服务或上游已就绪。

| 状态码 | 优先排查 |
| --- | --- |
| 400 / 404 / 405 | 查询参数、路径、请求方式，是否使用无请求体的 GET。 |
| 401 / 403 | 设备或会话是否有效、验证后是否返回单一账户、入口与适配器密钥是否一致。 |
| 422 / 424 | 官方账号需要验证，或没有授权且可直接读取的媒体地址。 |
| 429 | 适配器并发已满或上游限流。 |
| 502 / 503 / 504 | 检查上游响应、验证服务和适配器可达性、是否仍使用关闭片段以及请求耗时。 |

## 联调验收

适配器测试使用本机两个随机 HTTP 端口，运行真实 Dart 处理器和模拟上游，测试客户端模拟前置入口：

```sh
flutter test --no-pub test/gateway_server_test.dart -r expanded
```

测试覆盖四个来源的四类请求、精确签名、账户变化与 nonce、伪造头替换、重复或缺失身份头、参数校验、资源 ID、HTTPS、上游错误与重定向、非法 UTF-8/JSON、大小限制、超时以及并发恢复。客户端另外验证缓存、歌词与封面协议。

本机安装 Caddy 后，可在 macOS 或 Linux 上额外运行 HTTPS 链路测试（默认跳过）：

```sh
flutter test --no-pub --dart-define=OPENM_TEST_CADDY=true test/caddy_gateway_test.dart -r expanded
```

测试只使用回环地址和临时端口，启动真实 Caddy 和 Dart 适配器，使用临时 CA、模拟验证服务和模拟上游。检查默认拒绝，并分别以 OpenM JSON 和 Meting 3.4.13 两种模式验证客户端自报身份清理、验证成功但缺少账户、撤销后拒绝，以及四个来源的搜索、音频地址、歌词、封面字节、WAV 下载和缓存命中。临时证书仅由测试客户端信任，不写入系统信任库。此项不验证系统解码或真实平台内容。

获得真实授权配置后，应逐项记录以下结果；目前这些真实内容测试均待执行：

| 验收 | 预期 |
| --- | --- |
| 未验证设备、已过期/注销/撤销会话 | 入口拒绝，上游没有请求。 |
| 已验证设备提交四源搜索 | 返回当前账户有权查看的曲目，封面和歌词独立编号正确。 |
| 播放与拖动 | HTTPS 音频可由目标设备直接读取；权限不足明确失败。 |
| 歌词与封面 | 有内容时显示；缺失时正常回退，不将音频 URL 当歌词。 |
| 下载后断网、重启 | 完成的缓存与歌单、已保存歌词仍可用。 |
| 删除音频缓存 | 歌单和歌词保留；再次在线播放重新检查授权。 |
| 注销、权限不足、限流和弱网 | 请求被拒绝或超时，界面可恢复，没有半成品缓存。 |

当前实现根据仓库协议与已核对的 OpenMusic 账户断言约定适配，不能据此声称支持所有 Meting 版本。仓库没有真实授权上游配置；模拟协议通过不能证明四个平台的真实搜索、播放或下载可用。
