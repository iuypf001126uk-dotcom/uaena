# 一起听中继自建说明

一起听只同步歌曲标识与播放状态，**不传音频、不传 Cookie、不传任何登录态**。
每台设备用自己的账号在本地解析播放同一首歌。中继是一个轻量服务：建房、
发房间码、WebSocket 广播状态。可用任意语言实现（Node、Python 标准库、
Cloudflare Workers 等均可），下文是客户端期望的协议。

## 部署要点

- 需要一个公网 HTTPS 域名，WebSocket 走 `wss://` 同域名。
- 服务只监听本机端口时，用 nginx 等反向代理把 `/together` 路径转发过去，
  并开启 WebSocket Upgrade 转发。
- 房间状态只放内存即可：空房与非主动断线保留 30 分钟（便于重连同码恢复），
  主动离开/解散立即销毁；有人在房时最长保留 12 小时，到点有人自动续。
- 限流与白名单：丢弃客户端消息中的 Cookie、播放 URL 等字段，只接受下文
  定义的字段；单房最多 8 人。
- 部署完成后，把客户端远程配置设为
  `together: { "enabled": true, "baseUrl": "https://<你的域名>/together" }`。

下文以 `BASE` 表示中继根地址（如 `https://example.com/together`）。

## HTTP 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `BASE/health` | 健康检查，返回 `{ok, service, version, serverTs}` |
| POST | `BASE/rooms` | 建房，返回 201 `{code, serverTs}`，`code` 为 6 位房间码（大写字母+数字，去掉 0/O/1/I/L 易混字符） |
| GET | `BASE/rooms/:code` | 查房：200 `{exists, memberCount, hostId, createdAt, serverTs}`；不存在 404 `{error:"room_not_found"}` |
| GET (Upgrade) | `BASE/rooms/:code/ws?name=<昵称>` | WebSocket 加入；房间不存在 404，满员（8 人）403 `{error:"room_full"}` |

建房流程：房主 `POST /rooms` 拿到房间码 → 自己连 WS 加入（第一个加入者自动
成为房主）→ 把房间码发给对方 → 对方连同一 WS 地址加入。房间码大小写不敏感
（服务端转大写）。房主离开/断线时房主自动移交给最早加入的剩余成员；房主也可
主动发 `dissolve` 解散全房。

## WebSocket 消息（JSON 文本帧）

### 服务端 → 客户端

```jsonc
// 连上后第一条：当前全量状态，晚加入者靠它对齐
{"type":"welcome","room":"ABC234",
 "you":{"id":"<uuid>","name":"甲","isHost":true},
 "hostId":"<uuid>",
 "members":[{"id":"<uuid>","name":"甲","joinedAt":1730000000000,"isHost":true}],
 "state":{ /* 见下方 state 结构 */ },
 "serverTs":1730000000000}

// 任何播放控制后广播给全房（含发送者），seq 单调递增，以最后一条为准
{"type":"state","action":"pause","origin":"<操作者uuid>","serverTs":1730000000000,
 "state":{
   "track":{"platform":"netease","id":"111","title":"歌名","artist":"歌手",
            "cover":"https://…/cover.jpg","durationSec":200,"album":"专辑(可选)"},
   "queue":[ /* track 数组，最多 200 */ ],
   "queueIndex":0,
   "playing":false,
   "positionSec":42.5,          // updatedAtMs 时刻的播放位置（秒）
   "updatedAtMs":1730000000000, // 服务端时间戳（毫秒）
   "seq":7,
   "updatedBy":"<uuid>"
 }}

// 成员变化：event = join / leave / host_changed
{"type":"presence","event":"host_changed","memberId":"<离开者uuid>",
 "hostId":"<新房主uuid>","members":[/* 同 welcome */],"serverTs":1730000000000}

// 时钟对时回复
{"type":"pong","clientTs":1730000000000,"serverTs":1730000000000}

// 房主解散
{"type":"dissolved","by":"<uuid>","serverTs":1730000000000}
```

### 客户端 → 服务端

```jsonc
// 播放控制：action 取值 play / pause / seek / track / queue 等，
// 携带目标 state（track、queue、queueIndex、playing、positionSec），
// 服务端盖上 seq 与 updatedAtMs 后广播全房
{"type":"control","action":"track","state":{ /* 同上 state 结构 */ }}

// 时钟对时
{"type":"ping","clientTs":1730000000000}

// 主动离开 / 房主解散
{"type":"leave"}
{"type":"dissolve"}
```

## 客户端对齐规则（实现中继时需配合）

- 客户端收到 `state` 后按 `seq` 取最新，旧 seq 不覆盖新状态；自己发出的
  控制回声同歌时只更新房间状态，不重复切歌。
- 播放位置用 `positionSec + (本地估算的服务端当前时间 - updatedAtMs)` 推算，
  靠 ping/pong 对时校准时钟偏移；漂移校准只对同一首歌生效。
- 断线重连用同一房间码重新加入，靠 `welcome` 全量状态恢复；非主动断线时
  服务端保留房间 30 分钟，避免重连撞 404。
