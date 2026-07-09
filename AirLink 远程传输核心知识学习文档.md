下面这份文档可以作为你学习 AirLink「远程混合传输」的知识路线。它不是单纯讲概念，而是围绕你的产品场景来讲：

AirLink 要实现：局域网直传、非局域网 P2P、失败后 TURN/Relay/对象存储转发，并且保证传输安全。

------

# **AirLink 远程传输核心知识学习文档**

## **1. 整体知识地图**

AirLink 从「局域网传输」升级到「远程传输」，会涉及这些核心知识：

```text
1. 局域网发现
   - UDP Broadcast
   - mDNS / Bonjour
   - HTTP 本地直传

2. 设备在线体系
   - 账号系统
   - 设备注册
   - 设备在线状态
   - WebSocket 长连接

3. 信令系统
   - WebSocket 信令
   - 信令服务器
   - Offer / Answer
   - ICE Candidate 转发

4. WebRTC
   - PeerConnection
   - DataChannel
   - SDP
   - ICE
   - STUN
   - TURN

5. NAT 穿透
   - 公网 IP
   - 内网 IP
   - NAT 类型
   - UDP 打洞
   - P2P 成功率

6. Relay / TURN / 中继
   - TURN 中继
   - 自研 Relay 中继
   - 流式转发
   - 临时缓存

7. 对象存储转发
   - OSS / COS / S3 / R2
   - 预签名 URL
   - 分片上传
   - 生命周期清理

8. 安全加密
   - TLS / HTTPS / WSS
   - 设备密钥
   - 公钥 / 私钥
   - 会话密钥
   - 端到端加密
   - AES-GCM / ChaCha20-Poly1305
   - X25519 / ECDH
```

你可以按下面这个顺序学，不要一开始就直接啃 WebRTC 全套。

------

# **2. AirLink 当前版本：局域网直传**

你现在的基础方案是：

```text
同一 Wi-Fi 下：

设备 A
  ↓ UDP 广播发现
设备 B
  ↓ HTTP 请求确认
设备 B 弹窗接收
  ↓ HTTP Stream 上传
设备 B 保存文件
```

核心技术：

```text
UDP Broadcast / mDNS
+
本地 HTTP Server
+
HTTP Client
+
文件流式读写
```

这个阶段不需要服务器，速度最快，成本最低。

## **2.1 局域网直传流程**

```text
设备 A 打开 AirLink
设备 B 打开 AirLink

A 每隔 2 秒广播：
我是 Brin 的 MacBook，我的 IP 是 192.168.1.20，端口是 53318

B 收到广播：
发现 Brin 的 MacBook

B 发送文件给 A：
POST http://192.168.1.20:53318/api/transfer/request

A 弹窗：
是否接收？

A 同意后：
B POST /api/transfer/upload

A 边接收边保存文件
```

## **2.2 这个阶段你需要掌握**

```text
1. Socket 基础
2. UDP 广播
3. HTTP Server
4. HTTP Client
5. 文件流式传输
6. 大文件不能一次性读进内存
7. 传输进度计算
8. 设备在线状态维护
```

------

# **3. 为什么非局域网不能直接传？**

假设你在公司，另一台电脑在家里：

```text
手机 A：
10.10.5.20

家里电脑 B：
192.168.1.88
```

这两个 IP 都是内网 IP。

它们不能直接访问对方。

原因是大部分设备都藏在 NAT 后面。

------

# **4. NAT 是什么？**

NAT 可以理解为路由器帮内网设备共享公网 IP。

例如你家里有：

```text
MacBook: 192.168.1.20
Windows: 192.168.1.88
iPhone: 192.168.1.102
```

它们访问互联网时，对外看到的可能都是同一个公网 IP：

```text
公网 IP: 23.45.67.89
```

路由器会维护一张映射表：

```text
192.168.1.20:50001 → 23.45.67.89:62001
192.168.1.88:50002 → 23.45.67.89:62002
192.168.1.102:50003 → 23.45.67.89:62003
```

外部设备无法直接访问：

```text
192.168.1.20
```

因为这个地址只在你家里有效。

------

# **5. P2P 穿透要解决什么？**

P2P 要解决的问题是：

两个都在 NAT 后面的设备，如何尽量直接建立连接？

比如：

```text
设备 A 在公司网络后面
设备 B 在家里路由器后面
```

正常情况下 A 访问不了 B，B 也访问不了 A。

P2P 穿透的核心思路是：

```text
1. A 和 B 都主动连接一个公网服务器
2. 服务器知道 A 和 B 的公网地址
3. 服务器把双方的公网地址告诉对方
4. A 和 B 同时向对方公网地址发包
5. NAT 映射被打开
6. 双方直接连上
```

这就是常说的：

```text
UDP Hole Punching
```

也叫：

```text
UDP 打洞
```

------

# **6. STUN 是什么？**

STUN 的作用是：

帮客户端知道自己在公网中看起来是什么 IP 和端口。

客户端自己只知道：

```text
本地 IP: 192.168.1.20
本地端口: 50001
```

但服务器看到的是：

```text
公网 IP: 23.45.67.89
公网端口: 62001
```

STUN 服务器会告诉客户端：

```text
你的公网地址是 23.45.67.89:62001
```

## **6.1 STUN 在 AirLink 中的作用**

```text
设备 A 连接 STUN
获得 A 的公网地址

设备 B 连接 STUN
获得 B 的公网地址

A 和 B 通过信令服务器交换公网地址

然后尝试 P2P 连接
```

## **6.2 注意**

STUN 只负责告诉你公网地址。

它不负责转发文件。

如果网络环境不复杂，STUN + P2P 就可能成功。

------

# **7. TURN 是什么？**

TURN 是 P2P 失败后的中继方案。

当 A 和 B 无法直连时：

```text
设备 A → TURN 服务器 → 设备 B
```

TURN 的作用是：

作为中间人帮你转发数据。

## **7.1 TURN 和 Relay 的关系**

你可以简单理解：

```text
TURN 是 WebRTC 标准里的中继服务器
Relay 是你自己实现的业务中继服务器
```

它们本质上都是：

```text
数据中转
```

区别是：

```text
TURN：配合 WebRTC ICE 使用，协议标准化
Relay：你自己定义 HTTP/WebSocket/TCP 转发逻辑
```

## **7.2 TURN 的缺点**

TURN 成本高。

因为文件数据经过服务器：

```text
用户上传 1GB
服务器接收 1GB
服务器再发出 1GB
```

服务器带宽压力接近：

```text
2GB 流量
```

所以 AirLink 应该优先：

```text
局域网直传 > P2P 直连 > TURN/Relay 中继 > 对象存储
```

------

# **8. WebRTC 是什么？**

WebRTC 最初是浏览器实时音视频通信技术，但它不只可以传音视频，也可以传任意二进制数据。

AirLink 远程传文件可以用：

```text
WebRTC DataChannel
```

DataChannel 可以理解成：

WebRTC 提供的一条 P2P 数据通道。

它可以传：

```text
文本
JSON
二进制文件分片
```

## **8.1 WebRTC 帮你解决了什么？**

WebRTC 帮你封装了很多复杂问题：

```text
1. NAT 穿透
2. STUN
3. TURN
4. ICE 连接选择
5. 加密传输
6. P2P 建连
7. 网络候选地址收集
8. 拥塞控制
9. DataChannel 数据传输
```

所以你不需要自己从零实现 UDP 打洞。

------

# **9. WebRTC 中几个关键词**

## **9.1 PeerConnection**

PeerConnection 是 WebRTC 连接对象。

你可以理解成：

```text
一台设备和另一台设备之间的连接管理器
```

它负责：

```text
1. 创建 Offer
2. 接收 Answer
3. 收集 ICE Candidate
4. 建立 P2P / TURN 连接
5. 创建 DataChannel
```

------

## **9.2 DataChannel**

DataChannel 是真正传文件的通道。

AirLink 中可以这样用：

```text
控制消息：JSON
文件数据：二进制 chunk
```

例如：

```text
发送 file_meta
发送 chunk_0
发送 chunk_1
发送 chunk_2
...
发送 file_complete
```

------

## **9.3 SDP**

SDP 是连接描述信息。

你可以先粗暴理解为：

SDP 是双方建立 WebRTC 连接时交换的配置说明书。

里面包含：

```text
支持的协议
加密参数
媒体/数据通道信息
网络候选信息
```

WebRTC 建连时，一方会生成：

```text
Offer SDP
```

另一方会生成：

```text
Answer SDP
```

------

## **9.4 Offer / Answer**

WebRTC 建连是这样的：

```text
设备 A：我想和你建立连接，这是我的 Offer
设备 B：可以，这是我的 Answer
```

流程：

```text
A 创建 PeerConnection
A 创建 DataChannel
A createOffer()
A setLocalDescription(offer)
A 通过信令服务器把 offer 发给 B

B 收到 offer
B setRemoteDescription(offer)
B createAnswer()
B setLocalDescription(answer)
B 通过信令服务器把 answer 发给 A

A 收到 answer
A setRemoteDescription(answer)
```

------

## **9.5 ICE Candidate**

ICE Candidate 是 WebRTC 找到的可连接地址。

它可能包括：

```text
本地内网地址
公网映射地址
TURN 中继地址
```

例如：

```text
192.168.1.20:50001
23.45.67.89:62001
turn.airlink.app:3478
```

双方会不断收集 Candidate，并通过信令服务器交换。

WebRTC 会自动尝试哪条路径能连通。

------

# **10. ICE 是什么？**

ICE 全称是 Interactive Connectivity Establishment。

你可以理解为：

WebRTC 用来寻找最佳连接路径的一套机制。

ICE 会尝试：

```text
1. 本地直连
2. 公网地址直连
3. TURN 中继
```

最终选择一条能成功连接的路径。

## **10.1 ICE 连接优先级**

一般来说：

```text
host candidate：本地地址，局域网内可能可用
srflx candidate：STUN 得到的公网映射地址，P2P 可用
relay candidate：TURN 中继地址，兜底可用
```

你可以理解成：

```text
host 最便宜
srflx 次之
relay 最贵
```

------

# **11. WebSocket 信令是什么？**

WebRTC 本身不规定你怎么交换 Offer、Answer、Candidate。

也就是说：

WebRTC 只负责连接，信令交换要你自己实现。

你可以用：

```text
WebSocket
HTTP
MQTT
Socket.IO
Firebase
自研 TCP 长连接
```

但对 AirLink 来说，最适合的是：

```text
WebSocket
```

因为它能保持设备在线状态，也能实时转发消息。

------

# **12. 信令服务器是什么？**

信令服务器是 AirLink 远程传输的协调中心。

它不直接传文件，而是负责：

```text
1. 设备上线
2. 设备下线
3. 保存在线设备连接
4. 转发 transfer_request
5. 转发 transfer_accept
6. 转发 p2p_offer
7. 转发 p2p_answer
8. 转发 p2p_candidate
9. 通知 P2P 失败后降级
```

你可以把它理解成：

```text
牵线人
```

不是：

```text
搬运工
```

真正搬文件的是：

```text
LAN HTTP
WebRTC DataChannel
TURN
Relay
对象存储
```

------

# **13. WebSocket 信令流程**

## **13.1 设备上线**

设备启动后连接：

```text
wss://api.airlink.app/ws
```

发送：

```json
{
  "type": "device_online",
  "deviceId": "device-a",
  "deviceName": "Brin 的 MacBook",
  "platform": "macos",
  "appVersion": "1.0.0"
}
```

服务器保存：

```text
device-a → 当前 WebSocket 连接
```

------

## **13.2 发送远程文件请求**

设备 A 想发送文件给设备 B：

```json
{
  "type": "transfer_request",
  "requestId": "req-001",
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "payload": {
    "files": [
      {
        "fileName": "video.mp4",
        "fileSize": 1887436800,
        "sha256": "xxx"
      }
    ]
  }
}
```

信令服务器根据：

```text
toDeviceId = device-b
```

找到 B 的 WebSocket 连接，然后转发给 B。

B 弹窗：

```text
Brin 的 MacBook 想给你发送 video.mp4，是否接收？
```

B 同意后回：

```json
{
  "type": "transfer_accept",
  "transferId": "transfer-001",
  "fromDeviceId": "device-b",
  "toDeviceId": "device-a"
}
```

------

# **14. WebRTC P2P 建连完整流程**

下面是 AirLink 非局域网传输的核心流程。

```text
设备 A                    信令服务器                    设备 B

连接 WebSocket  ─────────▶
                         保存 A 在线

                                                   ◀───────── 连接 WebSocket
                         保存 B 在线

A 选择文件
A 选择设备 B
transfer_request ───────▶ 转发 ───────────────────▶ B

                                                   B 弹窗确认
A ◀────────────────────── 转发 ◀────────────────── transfer_accept

A 创建 PeerConnection
A 创建 DataChannel
A createOffer
p2p_offer ───────────────▶ 转发 ───────────────────▶ B

                                                   B setRemoteDescription
                                                   B createAnswer
A ◀────────────────────── 转发 ◀────────────────── p2p_answer

A setRemoteDescription

A ICE candidate ─────────▶ 转发 ───────────────────▶ B
A ◀────────────────────── 转发 ◀────────────────── B ICE candidate

ICE checking...
ICE connected...

DataChannel open

A 发送 file_meta ─────────────────────────────────▶ B
A 发送 file chunks ───────────────────────────────▶ B
A 发送 file_complete ─────────────────────────────▶ B

                                                   B 校验 hash
A ◀─────────────────────────────────────────────── complete_ack
```

------

# **15. 信令消息类型设计**

建议 AirLink 信令统一用这种格式：

```json
{
  "type": "message_type",
  "requestId": "uuid",
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "timestamp": 1778323200000,
  "payload": {}
}
```

## **15.1 常见消息类型**

```text
device_online
device_offline
device_ping
device_pong

transfer_request
transfer_accept
transfer_reject
transfer_cancel

p2p_offer
p2p_answer
p2p_candidate
p2p_connected
p2p_failed

relay_prepare
relay_ready
relay_failed

storage_prepare
storage_ready
```

------

# **16. WebRTC DataChannel 文件传输设计**

DataChannel 不能直接把一个 2GB 文件一次性发出去。

必须分片。

## **16.1 文件传输分片**

建议：

```text
移动端：64KB / chunk
桌面端：256KB / chunk
Relay HTTP：2MB ~ 8MB / chunk
对象存储：5MB ~ 16MB / part
```

WebRTC DataChannel 先用：

```text
64KB
```

更稳。

## **16.2 DataChannel 消息**

可以分成两类：

```text
1. 控制消息：JSON 字符串
2. 文件分片：二进制数据
```

控制消息：

```json
{
  "type": "file_meta",
  "transferId": "transfer-001",
  "fileId": "file-001",
  "fileName": "video.mp4",
  "fileSize": 1887436800,
  "chunkSize": 65536,
  "totalChunks": 28800,
  "sha256": "xxx"
}
```

文件分片建议自定义一个二进制包格式：

```text
| magic | version | type | fileId | chunkIndex | payload |
```

学习阶段可以先简单做：

```json
{
  "type": "chunk_meta",
  "fileId": "file-001",
  "chunkIndex": 0,
  "size": 65536
}
```

紧接着发送二进制 chunk。

不过正式实现更推荐：

```text
一个 chunk = header + payload
```

避免 JSON 和 binary 消息错位。

------

# **17. DataChannel 背压控制**

发送文件时，不能一直 `send()`。

因为 DataChannel 内部有缓冲区。

如果你发送太快：

```text
内存暴涨
卡顿
崩溃
连接断开
```

所以要关注：

```text
bufferedAmount
bufferedAmountLowThreshold
```

逻辑是：

```text
如果 bufferedAmount 太大：
暂停读取文件

等 bufferedAmount 降下来：
继续读取下一块
```

伪代码：

```dart
while (hasMoreChunks) {
  if (dataChannel.bufferedAmount > maxBufferedAmount) {
    await waitUntilBufferedAmountLow();
  }

  final chunk = await readNextChunk();
  dataChannel.send(chunk);
}
```

------

# **18. P2P 失败后怎么降级？**

P2P 不一定成功。

失败场景：

```text
1. 双方都是对称 NAT
2. 公司网络禁 UDP
3. 校园网限制
4. 运营商网络限制
5. 防火墙阻止
6. iOS 切后台
```

所以必须有状态机。

## **18.1 推荐状态机**

```text
CHECK_LAN
  ↓
LAN_DIRECT 可用 → 使用局域网直传
  ↓ 不可用
TRY_P2P
  ↓
P2P 成功 → 使用 WebRTC DataChannel
  ↓ 失败
TRY_RELAY
  ↓
Relay 成功 → 服务器中继
  ↓ 失败
TRY_OBJECT_STORAGE
  ↓
上传对象存储，生成临时下载
```

## **18.2 超时建议**

```text
LAN 检测：1 ~ 2 秒
P2P 尝试：8 ~ 15 秒
Relay 准备：3 秒
对象存储准备：3 秒
```

UI 提示：

```text
正在寻找最快连接...
正在尝试远程直连...
直连失败，已切换安全中继...
```

------

# **19. Relay 中继是什么？**

Relay 是你自己的公网转发服务。

当 P2P 不通时：

```text
设备 A → AirLink Relay → 设备 B
```

Relay 有两种模式。

## **19.1 流式中继**

```text
A 上传一块
Relay 立刻转给 B
```

优点：

```text
延迟低
不落盘
隐私更好
```

缺点：

```text
双方必须同时在线
断点续传复杂
```

## **19.2 临时缓存中继**

```text
A 上传到 Relay 临时目录
B 从 Relay 下载
```

优点：

```text
更稳定
接收方短暂掉线也可以恢复
```

缺点：

```text
需要服务器磁盘
需要清理策略
需要更严格加密
```

------

# **20. 对象存储转发是什么？**

对象存储转发适合：

```text
1. 接收方离线
2. 大文件传输
3. 跨网络极差的环境
4. 不要求实时
```

流程：

```text
A 请求服务端创建传输任务
服务端生成预签名上传 URL
A 上传文件到 OSS/S3/COS
B 上线后收到通知
B 使用预签名下载 URL 下载
下载完成后服务端删除文件
```

## **20.1 为什么要预签名 URL？**

客户端不能拿到对象存储的永久密钥。

错误做法：

```text
App 内置 OSS AccessKey
```

这会被反编译提取，风险很高。

正确做法：

```text
客户端请求你的服务端
服务端生成临时上传 URL
客户端用临时 URL 上传
```

------

# **21. 密钥系统基础**

远程传输要注意隐私。

尤其是 Relay / 对象存储模式，数据会经过服务器。

所以要考虑：

```text
端到端加密
```

也就是：

```text
发送方加密文件
服务端只看到密文
接收方解密文件
```

------

# **22. 对称加密和非对称加密**

## **22.1 对称加密**

对称加密是：

```text
同一个 key 加密
同一个 key 解密
```

常见算法：

```text
AES-GCM
ChaCha20-Poly1305
```

适合加密大文件。

优点：

```text
速度快
适合大数据
```

缺点：

```text
key 怎么安全给对方？
```

------

## **22.2 非对称加密**

非对称加密有：

```text
公钥 publicKey
私钥 privateKey
```

公钥可以给别人，私钥只能自己保存。

别人用你的公钥加密，只有你的私钥可以解密。

适合：

```text
加密小数据
交换密钥
身份认证
```

不适合直接加密 2GB 文件。

------

# **23. 为什么大文件不用 RSA/ECC 直接加密？**

因为非对称加密很慢，并且通常不能直接加密大文件。

正确方案是混合加密：

```text
1. 随机生成 fileKey
2. 使用 fileKey 对文件进行 AES-GCM 加密
3. 使用接收方 publicKey 加密 fileKey
4. 接收方用 privateKey 解密 fileKey
5. 接收方用 fileKey 解密文件
```

这就是常见的：

```text
混合加密
```

------

# **24. AirLink 推荐加密方案**

## **24.1 每台设备生成密钥对**

每个设备首次启动时生成：

```text
X25519 key pair
```

保存：

```text
publicKey：上传服务端
privateKey：保存在本机安全区
```

各平台保存位置：

```text
Android：Keystore
iOS：Keychain
macOS：Keychain
Windows：DPAPI / Credential Manager
```

## **24.2 每次传输生成文件密钥**

```text
fileKey = random 256-bit key
```

## **24.3 文件内容加密**

用：

```text
AES-256-GCM
```

或者：

```text
ChaCha20-Poly1305
```

对每个 chunk 加密。

## **24.4 fileKey 加密**

用接收方设备公钥加密 fileKey。

```text
encryptedFileKey = encrypt(fileKey, receiverPublicKey)
```

接收方收到后：

```text
fileKey = decrypt(encryptedFileKey, receiverPrivateKey)
```

------

# **25. ECDH 是什么？**

ECDH 是一种密钥协商方式。

它允许双方在不直接传输密钥的情况下，计算出同一个共享密钥。

例如：

```text
A 有 A_private + A_public
B 有 B_private + B_public

A 用 A_private + B_public 算出 sharedSecret
B 用 B_private + A_public 算出 sharedSecret

两个 sharedSecret 是一样的
```

这个 sharedSecret 可以派生出：

```text
sessionKey
```

然后用 sessionKey 加密传输内容。

在现代实现中，经常用：

```text
X25519
```

来做 ECDH。

------

# **26. 端到端加密设计简化版**

学习阶段可以先这样理解：

```text
设备 B 注册时上传 publicKey

设备 A 想给 B 发送文件：

1. A 随机生成 fileKey
2. A 用 fileKey 加密文件
3. A 用 B 的 publicKey 加密 fileKey
4. A 把 encryptedFileKey 和密文文件发给 B
5. B 用自己的 privateKey 解密 encryptedFileKey
6. B 得到 fileKey
7. B 用 fileKey 解密文件
```

这样即使走 Relay 或对象存储：

```text
服务器也看不到明文文件
```

------

# **27. HTTPS / WSS 还需要吗？**

需要。

端到端加密保护的是：

```text
文件内容
```

HTTPS / WSS 保护的是：

```text
客户端和服务器之间的传输通道
账号 token
信令消息
元数据
接口请求
```

所以两者不是替代关系。

正确组合是：

```text
HTTPS / WSS
+
端到端文件加密
```

------

# **28. 各模块之间的关系**

## **28.1 信令服务器和 WebRTC 的关系**

```text
信令服务器：
帮 A 和 B 交换 Offer / Answer / Candidate

WebRTC：
拿到这些信息后建立连接
```

信令服务器不懂文件内容，也不直接传文件。

------

## **28.2 STUN 和 TURN 的关系**

```text
STUN：
告诉你公网地址，帮助直连

TURN：
直连失败后帮你转发数据
```

------

## **28.3 WebRTC 和 DataChannel 的关系**

```text
WebRTC PeerConnection：
负责建立连接

DataChannel：
连接建立后用来传文件数据
```

------

## **28.4 Relay 和对象存储的关系**

```text
Relay：
适合双方在线，实时转发

对象存储：
适合接收方离线、大文件、稳定传输
```

------

# **29. AirLink 最终传输路径**

最终 AirLink 可以做成这样：

```text
用户点击发送文件
        ↓
TransferManager 创建任务
        ↓
检测是否局域网可达
        ↓
是：LAN HTTP 直传
        ↓ 否
检测对方是否在线
        ↓
在线：尝试 WebRTC P2P
        ↓
成功：DataChannel 传输
        ↓ 失败
尝试 TURN / Relay
        ↓
失败或对方离线
        ↓
对象存储转发
```

------

# **30. 推荐学习路线**

## **第一阶段：网络基础**

先学：

```text
1. IP 地址
2. 端口
3. TCP / UDP 区别
4. HTTP 基础
5. WebSocket 基础
6. NAT 是什么
7. 公网 IP / 内网 IP
```

目标：

```text
能理解为什么局域网能直连，公网不能直接访问内网设备。
```

------

## **第二阶段：局域网传输**

学：

```text
1. UDP Broadcast
2. mDNS / Bonjour
3. 本地 HTTP Server
4. 文件 stream 上传
5. 大文件分片
```

目标：

```text
完成 AirLink 局域网传输 MVP。
```

------

## **第三阶段：WebSocket 信令**

学：

```text
1. WebSocket 长连接
2. 服务端如何保存连接
3. 如何按 deviceId 转发消息
4. 心跳机制
5. 掉线重连
6. 消息 ack
```

目标：

```text
两个非局域网设备能互相看到在线状态，并能互发信令消息。
```

------

## **第四阶段：WebRTC 基础**

学：

```text
1. PeerConnection
2. DataChannel
3. Offer / Answer
4. SDP
5. ICE Candidate
6. STUN / TURN
```

目标：

```text
两个设备通过 WebSocket 交换信令，然后建立 WebRTC DataChannel。
```

------

## **第五阶段：文件分片传输**

学：

```text
1. chunk 分片
2. 进度计算
3. 断点续传
4. hash 校验
5. DataChannel bufferedAmount 背压
```

目标：

```text
可以通过 WebRTC DataChannel 发送一个文件。
```

------

## **第六阶段：Relay 和对象存储**

学：

```text
1. TURN 原理
2. coturn 部署
3. 自研 Relay 服务
4. 预签名 URL
5. Multipart Upload
6. 文件生命周期清理
```

目标：

```text
P2P 不通时，也能完成传输。
```

------

## **第七阶段：安全加密**

学：

```text
1. HTTPS / WSS
2. 对称加密
3. 非对称加密
4. ECDH
5. X25519
6. AES-GCM
7. 端到端加密
8. Keychain / Keystore / DPAPI
```

目标：

```text
服务端看不到用户文件明文。
```

------

# **31. 每个知识点你要掌握到什么程度？**

## **WebSocket**

你需要会：

```text
1. 客户端连接服务端
2. 服务端保存 deviceId -> connection
3. 服务端转发消息给指定设备
4. 心跳保活
5. 掉线重连
6. 消息重试
```

不用一开始就搞复杂集群。

------

## **信令服务器**

你需要会：

```text
1. 设备上线
2. 设备下线
3. 设备列表同步
4. 转发 transfer_request
5. 转发 p2p_offer
6. 转发 p2p_answer
7. 转发 p2p_candidate
```

重点不是业务数据库，而是：

```text
实时消息转发
```

------

## **WebRTC**

你需要会：

```text
1. 创建 PeerConnection
2. 配置 STUN / TURN
3. 创建 DataChannel
4. 交换 Offer / Answer
5. 交换 Candidate
6. 监听 connected / failed
7. 通过 DataChannel 发送二进制数据
```

------

## **TURN**

你需要会：

```text
1. 知道 TURN 是 P2P 失败后的兜底
2. 会部署 coturn
3. 会配置 turn server 地址
4. 知道 TURN 会消耗服务器流量
5. 知道要做限额和鉴权
```

------

## **密钥**

你需要会：

```text
1. 公钥和私钥的区别
2. 对称加密和非对称加密的区别
3. 为什么大文件用对称加密
4. 为什么 fileKey 要用接收方公钥加密
5. 私钥为什么不能上传服务器
6. Android / iOS 如何安全保存私钥
```

------

# **32. 最小学习 Demo 规划**

你可以按 Demo 来学，而不是纯看理论。

## **Demo 1：WebSocket 设备在线**

目标：

```text
Flutter 客户端连接 Node.js WebSocket 服务
发送 device_online
服务端保存在线设备
另一个客户端能看到在线设备
```

------

## **Demo 2：WebSocket 信令转发**

目标：

```text
设备 A 给设备 B 发 transfer_request
B 收到后返回 transfer_accept
```

------

## **Demo 3：WebRTC DataChannel 连接**

目标：

```text
A 和 B 通过 WebSocket 交换 offer/answer/candidate
DataChannel 成功打开
A 给 B 发一段文本
```

------

## **Demo 4：DataChannel 发送小文件**

目标：

```text
A 选择一个图片
按 64KB 分片
通过 DataChannel 发给 B
B 保存成文件
```

------

## **Demo 5：P2P 失败后 TURN**

目标：

```text
部署 coturn
WebRTC 配置 turn server
强制走 relay
确认仍能传输
```

------

## **Demo 6：端到端加密**

目标：

```text
B 生成公私钥
A 获取 B 公钥
A 生成 fileKey
A 加密文件
A 用 B 公钥加密 fileKey
B 解密 fileKey
B 解密文件
```

------

# **33. AirLink 推荐技术栈**

## **客户端 Flutter**

```yaml
dependencies:
  web_socket_channel: ^3.0.0
  flutter_webrtc: ^0.11.0
  crypto: ^3.0.0
  cryptography: ^2.7.0
  path_provider: ^2.1.0
  file_picker: ^8.0.0
  uuid: ^4.0.0
```

说明：

```text
web_socket_channel：WebSocket 信令
flutter_webrtc：WebRTC P2P / DataChannel
cryptography：X25519 / AES-GCM / ChaCha20-Poly1305
crypto：hash
file_picker：选择文件
path_provider：保存路径
uuid：生成 transferId / fileId
```

版本可以后续根据项目实际再调整。

------

## **服务端 Node.js/NestJS**

推荐学习阶段用：

```text
Node.js
+
ws
+
Redis 可选
+
PostgreSQL 可选
```

最小阶段甚至不需要数据库，内存保存在线设备即可。

服务端核心：

```text
Map<deviceId, WebSocket>
```

------

## **TURN 服务**

推荐：

```text
coturn
```

服务端部署：

```text
turn.airlink.app:3478
```

客户端配置：

```text
stun:turn.airlink.app:3478
turn:turn.airlink.app:3478
```

------

# **34. 最小信令服务器伪代码**

用 Node.js 表达逻辑：

```js
const WebSocket = require('ws');

const wss = new WebSocket.Server({ port: 8080 });

const devices = new Map();

wss.on('connection', (ws) => {
  let currentDeviceId = null;

  ws.on('message', (data) => {
    const message = JSON.parse(data.toString());

    if (message.type === 'device_online') {
      currentDeviceId = message.deviceId;
      devices.set(currentDeviceId, ws);

      console.log('device online:', currentDeviceId);
      return;
    }

    const targetDeviceId = message.toDeviceId;
    const targetWs = devices.get(targetDeviceId);

    if (targetWs && targetWs.readyState === WebSocket.OPEN) {
      targetWs.send(JSON.stringify(message));
    } else {
      ws.send(JSON.stringify({
        type: 'error',
        requestId: message.requestId,
        message: 'target device offline',
      }));
    }
  });

  ws.on('close', () => {
    if (currentDeviceId) {
      devices.delete(currentDeviceId);
      console.log('device offline:', currentDeviceId);
    }
  });
});
```

这就是最小信令服务器的核心。

正式版再加：

```text
鉴权
心跳
重连
ACK
消息过期
多实例
Redis
数据库
限流
日志
```

------

# **35. Flutter WebSocket 客户端伪代码**

```dart
class SignalingClient {
  WebSocketChannel? _channel;

  void connect(String deviceId) {
    _channel = WebSocketChannel.connect(
      Uri.parse('wss://api.airlink.app/ws'),
    );

    send({
      'type': 'device_online',
      'deviceId': deviceId,
      'deviceName': 'Brin 的 MacBook',
      'platform': 'macos',
    });

    _channel!.stream.listen((event) {
      final message = jsonDecode(event);
      handleMessage(message);
    });
  }

  void send(Map<String, dynamic> message) {
    _channel?.sink.add(jsonEncode(message));
  }

  void handleMessage(Map<String, dynamic> message) {
    switch (message['type']) {
      case 'transfer_request':
        break;
      case 'p2p_offer':
        break;
      case 'p2p_answer':
        break;
      case 'p2p_candidate':
        break;
    }
  }
}
```

------

# **36. WebRTC 建连伪代码**

```dart
class P2pConnectionManager {
  RTCPeerConnection? _peerConnection;
  RTCDataChannel? _dataChannel;

  Future<void> createConnection() async {
    final config = {
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
      ],
    };

    _peerConnection = await createPeerConnection(config);

    _peerConnection!.onIceCandidate = (candidate) {
      signaling.send({
        'type': 'p2p_candidate',
        'payload': candidate.toMap(),
      });
    };

    _peerConnection!.onDataChannel = (channel) {
      _dataChannel = channel;
      setupDataChannel(channel);
    };
  }

  Future<void> createOffer() async {
    _dataChannel = await _peerConnection!.createDataChannel(
      'file-transfer',
      RTCDataChannelInit(),
    );

    setupDataChannel(_dataChannel!);

    final offer = await _peerConnection!.createOffer();
    await _peerConnection!.setLocalDescription(offer);

    signaling.send({
      'type': 'p2p_offer',
      'payload': offer.toMap(),
    });
  }

  Future<void> handleOffer(Map<String, dynamic> offerMap) async {
    await createConnection();

    final offer = RTCSessionDescription(
      offerMap['sdp'],
      offerMap['type'],
    );

    await _peerConnection!.setRemoteDescription(offer);

    final answer = await _peerConnection!.createAnswer();
    await _peerConnection!.setLocalDescription(answer);

    signaling.send({
      'type': 'p2p_answer',
      'payload': answer.toMap(),
    });
  }

  Future<void> handleAnswer(Map<String, dynamic> answerMap) async {
    final answer = RTCSessionDescription(
      answerMap['sdp'],
      answerMap['type'],
    );

    await _peerConnection!.setRemoteDescription(answer);
  }

  Future<void> handleCandidate(Map<String, dynamic> candidateMap) async {
    final candidate = RTCIceCandidate(
      candidateMap['candidate'],
      candidateMap['sdpMid'],
      candidateMap['sdpMLineIndex'],
    );

    await _peerConnection!.addCandidate(candidate);
  }

  void setupDataChannel(RTCDataChannel channel) {
    channel.onMessage = (message) {
      if (message.isBinary) {
        // handle file chunk
      } else {
        // handle json control message
      }
    };
  }
}
```

------

# **37. 学习时最容易混淆的点**

## **37.1 WebSocket 不是用来传大文件的吗？**

可以传，但不推荐作为主方案。

WebSocket 更适合：

```text
信令
小消息
状态同步
```

大文件走：

```text
局域网 HTTP
WebRTC DataChannel
Relay HTTP
对象存储
```

------

## **37.2 STUN 会转发文件吗？**

不会。

STUN 只告诉你：

```text
你的公网 IP 和端口是什么
```

------

## **37.3 TURN 是不是等于云盘？**

不是。

TURN 是实时中继，不适合离线保存。

离线保存应该用：

```text
对象存储
```

------

## **37.4 WebRTC 是不是一定 P2P？**

不一定。

WebRTC 会优先 P2P。

如果 P2P 不通，可以走 TURN。

此时数据路径是：

```text
A → TURN → B
```

------

## **37.5 有了 HTTPS 还要端到端加密吗？**

如果只是局域网和 P2P，HTTPS/WebRTC 内置加密基本够用。

但如果你要做：

```text
Relay
对象存储
服务器中转
```

就应该做端到端加密，避免服务器看到文件明文。

------

# **38. 你现在最应该先学什么？**

结合 AirLink 当前进度，我建议你按这个顺序：

```text
1. 先完成局域网 UDP + HTTP 文件传输
2. 学 WebSocket，做设备在线 Demo
3. 学信令服务器，做消息转发 Demo
4. 学 WebRTC DataChannel，先传文本
5. 用 DataChannel 传小文件
6. 部署 coturn，验证 TURN 中继
7. 最后学端到端加密和对象存储
```

不要一开始同时学：

```text
WebRTC + TURN + 加密 + 对象存储 + 账号体系
```

很容易爆炸。

------

# **39. 最小闭环目标**

你近期可以先定一个清晰目标：

## **阶段目标 A：局域网版**

```text
Android ↔ macOS
Windows ↔ Android
iOS ↔ macOS

同 Wi-Fi 下互传文件
```

## **阶段目标 B：信令版**

```text
两台设备不在同一局域网
打开 App 后都显示在线
A 可以给 B 发一个 transfer_request
B 可以收到并确认
```

## **阶段目标 C：P2P 版**

```text
A 和 B 通过 WebRTC DataChannel 建连
A 给 B 发送一句 hello
```

## **阶段目标 D：远程文件版**

```text
A 通过 DataChannel 给 B 发送一个小图片
B 保存成功
```

## **阶段目标 E：可用远程版**

```text
P2P 成功走 P2P
P2P 失败走 TURN
传输完成后有进度、速度、状态
```

------

# **40. 总结**

AirLink 远程传输的核心可以这样理解：

```text
WebSocket 信令：
负责让两个设备交换建连信息

WebRTC：
负责尽量让两个设备直接连上

STUN：
告诉设备自己的公网地址

TURN：
直连失败时帮忙中继

Relay：
你自己实现的业务中继

对象存储：
适合离线和大文件转发

端到端加密：
保证服务器看不到文件内容

设备密钥：
用来建立信任和加密文件密钥
```

最终你要做的不是单独学一个 WebRTC，而是把它们串成一个完整系统：

```text
设备在线
↓
发送请求
↓
接收确认
↓
交换信令
↓
尝试 P2P
↓
失败降级
↓
分片传输
↓
校验文件
↓
安全保存
```

这就是 AirLink 从局域网快传升级为真正跨网络文件传输工具的完整技术路线。