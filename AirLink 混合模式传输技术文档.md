下面是一份适合 AirLink 后续升级的 **混合模式传输技术文档**。核心目标是：

同局域网优先走局域网直连；非局域网优先尝试 P2P；P2P 失败后自动降级到公网中继或对象存储转发。

------

# **AirLink 混合模式传输技术文档**

## **1. 目标**

AirLink 当前 MVP 方案是：

```text
同一局域网：
UDP 发现设备
+
HTTP 局域网直传
```

这个方案适合同 Wi-Fi 下的 Mac、Windows、Android、iOS 互传文件，速度快、成本低、实现简单。

后续如果想支持：

```text
不在同一 Wi-Fi
跨城市
移动网络与家庭宽带之间
公司网络与家里电脑之间
远程给朋友发文件
```

就需要增加公网传输能力。

混合模式最终目标是：

```text
1. 同局域网：UDP / mDNS 发现 + HTTP 直传
2. 非局域网：信令服务器协助 + P2P 穿透
3. P2P 失败：公网中继服务器转发
4. 大文件/离线：对象存储中转
```

------

# **2. 总体架构**

## **2.1 架构图**

```text
┌────────────────────┐
│     设备 A          │
│ Android / iOS / PC  │
└─────────┬──────────┘
          │
          │ 1. 局域网发现
          │ UDP / mDNS
          │
          ▼
┌────────────────────┐
│     设备 B          │
│ Mac / Windows / iOS │
└────────────────────┘


非局域网模式：

┌────────────────────┐
│      设备 A         │
└─────────┬──────────┘
          │
          │ WebSocket 信令
          ▼
┌────────────────────┐
│   AirLink 信令服务   │
│ Login / Device / SDP │
└─────────┬──────────┘
          │
          │ WebSocket 信令
          ▼
┌────────────────────┐
│      设备 B         │
└────────────────────┘


P2P 失败后：

┌──────────┐        ┌──────────────┐        ┌──────────┐
│  设备 A   │ ─────▶ │ Relay 中继服务 │ ─────▶ │  设备 B   │
└──────────┘        └──────────────┘        └──────────┘


大文件 / 离线：

┌──────────┐        ┌──────────────┐        ┌──────────┐
│  设备 A   │ ─────▶ │ 对象存储 OSS/S3 │ ─────▶ │  设备 B   │
└──────────┘        └──────────────┘        └──────────┘
```

------

# **3. 传输模式优先级**

AirLink 可以设计一个统一的传输策略：

```text
优先级 1：LAN_DIRECT
同局域网 HTTP 直传

优先级 2：P2P_DIRECT
非局域网 P2P 穿透直连

优先级 3：RELAY_TRANSFER
公网中继服务器转发

优先级 4：OBJECT_STORAGE
对象存储上传下载
```

代码层面可以定义：

```dart
enum TransferMode {
  lanDirect,
  p2pDirect,
  relay,
  objectStorage,
}
```

传输策略：

```text
1. 判断目标设备是否在同局域网
2. 如果在同局域网，使用 LAN_DIRECT
3. 如果不在同局域网，尝试 P2P_DIRECT
4. P2P 建连失败或超时，降级到 RELAY_TRANSFER
5. 如果目标设备离线，或者文件很大，使用 OBJECT_STORAGE
```

------

# **4. 同局域网传输方案**

## **4.1 继续保留现有方案**

同局域网内仍然使用：

```text
UDP Broadcast / mDNS 设备发现
+
本地 HTTP Server
+
HTTP Stream 文件上传
```

这是 AirLink 的核心优势。

## **4.2 局域网判断逻辑**

判断是否同局域网可以结合几种方式：

### **方式一：UDP 发现到了设备**

如果设备 B 能通过 UDP / mDNS 被 A 发现，则认为可以尝试局域网直连。

```text
UDP discovered == true
→ LAN_DIRECT
```

### **方式二：IP 网段判断**

比如：

```text
设备 A: 192.168.1.20
设备 B: 192.168.1.88
子网掩码: 255.255.255.0
```

同属于：

```text
192.168.1.0/24
```

可以认为大概率同局域网。

### **方式三：HTTP Ping**

发送方请求目标设备：

```http
GET http://192.168.1.88:53318/api/device/ping
```

如果 1 秒内返回成功：

```text
LAN_DIRECT 可用
```

### **推荐策略**

不要只靠 IP 判断，应该以实际连通性为准：

```text
UDP/mDNS 发现
+
HTTP ping 成功
=
LAN_DIRECT
```

------

# **5. 非局域网传输整体流程**

非局域网下，两个设备无法直接通过内网 IP 互相访问，需要引入服务端。

服务端至少包含：

```text
1. 账号/设备服务
2. 信令服务器
3. STUN 服务
4. TURN / Relay 中继服务
5. 对象存储服务
```

整体流程：

```text
1. 设备 A、设备 B 登录 AirLink 账号
2. 两台设备都与信令服务器保持 WebSocket 长连接
3. 设备 A 选择设备 B 发送文件
4. 服务端判断设备 B 在线
5. A 与 B 通过信令服务器交换连接信息
6. 双方尝试 P2P 穿透
7. 如果 P2P 成功，走 P2P 直传
8. 如果 P2P 失败，自动切到中继
9. 如果 B 离线，走对象存储
```

------

# **6. 信令服务器设计**

## **6.1 信令服务器作用**

信令服务器本身不负责传输文件，它只负责：

```text
1. 设备上线 / 下线
2. 设备状态同步
3. 转发 P2P 建连信息
4. 转发传输请求
5. 协调接收确认
6. 协调降级策略
```

可以理解为：

信令服务器是“牵线”的，真正的文件数据优先不经过它。

------

## **6.2 WebSocket 连接**

每台设备启动后连接信令服务器：

```text
wss://api.airlink.app/ws
```

连接参数：

```json
{
  "token": "user-login-token",
  "deviceId": "device-a",
  "platform": "android",
  "appVersion": "1.0.0"
}
```

服务端维护在线设备表：

```text
userId
deviceId
platform
deviceName
connectionId
publicIp
localIps
natType
online
lastSeen
```

------

## **6.3 信令消息格式**

统一格式：

```json
{
  "type": "message_type",
  "requestId": "req-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "timestamp": 1778323200000,
  "payload": {}
}
```

------

## **6.4 常见信令类型**

```text
device_online
device_offline
device_list_sync

transfer_request
transfer_accept
transfer_reject

p2p_offer
p2p_answer
p2p_candidate

p2p_connected
p2p_failed

relay_prepare
relay_ready

storage_prepare
storage_ready
```

------

# **7. P2P 穿透方案**

## **7.1 推荐技术路线**

跨平台文件传输做 P2P，比较推荐两条路线。

## **方案 A：WebRTC DataChannel**

推荐程度：高。

WebRTC 原生支持：

```text
STUN
TURN
ICE
NAT 穿透
加密传输
拥塞控制
数据通道
```

优点：

```text
1. 跨平台成熟
2. 自动处理 ICE 候选地址
3. P2P 失败后可自动走 TURN
4. DataChannel 可传二进制数据
5. 默认加密
```

缺点：

```text
1. Flutter 接入复杂度较高
2. 大文件传输需要自己做分片、背压、重试
3. 移动端后台限制仍然存在
```

Flutter 可考虑使用：

```text
flutter_webrtc
```

------

## **方案 B：自研 UDP Hole Punching + QUIC**

推荐程度：中高，但实现复杂。

技术组合：

```text
STUN 获取公网地址
+
UDP Hole Punching
+
QUIC / 自定义可靠传输
```

优点：

```text
1. 性能好
2. 可控性强
3. 适合大文件
4. 后续可以做类似 Syncthing / Resilio 的传输层
```

缺点：

```text
1. 开发成本高
2. NAT 类型兼容麻烦
3. iOS / Android 后台 UDP 约束更多
4. 安全、重传、拥塞控制都要自己处理
```

对 AirLink 来说，建议：

```text
第一阶段：WebRTC DataChannel
第二阶段：性能瓶颈明显后，再考虑 QUIC
```

------

# **8. WebRTC P2P 实现方案**

## **8.1 WebRTC 建连流程**

```text
设备 A                       信令服务器                      设备 B

创建 PeerConnection
生成 Offer
   │
   │ p2p_offer
   ├──────────────────────────▶
                              │ 转发 Offer
                              ├──────────────────────────▶
                                                   设置 RemoteOffer
                                                   创建 Answer
                              ◀──────────────────────────┤
                              p2p_answer
   ◀──────────────────────────┤
设置 RemoteAnswer

双方开始收集 ICE Candidate

   │ p2p_candidate
   ├──────────────────────────▶
                              ├──────────────────────────▶

   ◀──────────────────────────┤
                              ◀──────────────────────────┤

ICE 连接成功
DataChannel 打开
开始传输文件
```

------

## **8.2 ICE Server 配置**

客户端配置：

```dart
final configuration = {
  'iceServers': [
    {
      'urls': [
        'stun:stun.airlink.app:3478',
      ],
    },
    {
      'urls': [
        'turn:turn.airlink.app:3478?transport=udp',
        'turn:turn.airlink.app:3478?transport=tcp',
        'turns:turn.airlink.app:5349',
      ],
      'username': 'temp-user',
      'credential': 'temp-password',
    },
  ],
};
```

说明：

```text
STUN：帮助双方知道自己的公网 IP 和端口
TURN：P2P 失败时可作为中继
```

------

## **8.3 DataChannel 文件传输**

WebRTC DataChannel 适合发送二进制数据，但不能直接一口气写整个文件，需要分片。

建议分片大小：

```text
64 KB ~ 256 KB
```

移动端可以先用：

```text
64 KB
```

桌面端可以调到：

```text
256 KB
```

文件发送流程：

```text
1. 发送 file_meta
2. 接收方确认 ready
3. 发送 chunk
4. 控制 bufferedAmount，避免内存堆积
5. 发送完成后发送 file_complete
6. 接收方校验 hash
7. 返回 complete_ack
```

------

## **8.4 DataChannel 消息类型**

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

chunk 可以用二进制，也可以在二进制前加 header。

简单方案：

```text
控制消息：JSON 文本
文件分片：Binary
```

二进制 chunk header：

```text
| magic 2 bytes | type 1 byte | fileId 16 bytes | chunkIndex 4 bytes | payload |
```

MVP 可以先简单一些：

```json
{
  "type": "chunk_header",
  "fileId": "file-001",
  "chunkIndex": 123,
  "size": 65536
}
```

然后紧接着发送 binary chunk。

不过更推荐一个 chunk 用一个二进制包，减少消息同步复杂度。

------

# **9. P2P 失败降级策略**

## **9.1 P2P 失败场景**

常见失败原因：

```text
1. 双方都是对称型 NAT
2. 公司网络限制 UDP
3. 移动网络运营商限制
4. 防火墙阻止
5. iOS 后台限制
6. WebRTC ICE 超时
```

------

## **9.2 超时策略**

建议：

```text
LAN_DIRECT 尝试：1 ~ 2 秒
P2P_DIRECT 尝试：8 ~ 15 秒
Relay 准备：3 秒
对象存储准备：3 秒
```

整体用户体验：

```text
正在寻找最快路径...
已切换为直连传输
或者
直连失败，已使用安全中继传输
```

不要把复杂技术细节暴露给普通用户。

------

## **9.3 降级状态机**

```text
INIT
 │
 ▼
CHECK_LAN
 │
 ├── LAN 可用 ─────▶ LAN_DIRECT
 │
 └── LAN 不可用
        │
        ▼
     TRY_P2P
        │
        ├── P2P 成功 ─────▶ P2P_DIRECT
        │
        └── P2P 失败
               │
               ▼
           TRY_RELAY
               │
               ├── Relay 可用 ─────▶ RELAY_TRANSFER
               │
               └── Relay 不可用
                      │
                      ▼
                OBJECT_STORAGE
```

------

# **10. 公网中继方案**

## **10.1 中继服务作用**

Relay 中继用于：

```text
1. P2P 穿透失败
2. 双方都在线
3. 文件需要实时传输
4. 不想落盘到对象存储
```

设备 A 上传到 Relay，Relay 边收边转发给设备 B。

------

## **10.2 Relay 工作模式**

### **模式一：流式转发**

```text
设备 A → Relay → 设备 B
```

Relay 不保存完整文件，只做流式管道。

优点：

```text
1. 延迟低
2. 隐私更好
3. 不占用大量磁盘
```

缺点：

```text
1. 双方必须同时在线
2. 网络中断后恢复复杂
3. Relay 带宽成本高
```

------

### **模式二：临时缓存**

```text
设备 A → Relay 临时缓存 → 设备 B
```

Relay 可以临时保存文件，比如 10 分钟或 1 小时。

优点：

```text
1. 抗网络抖动更好
2. 接收方短暂掉线也能恢复
3. 适合中小文件
```

缺点：

```text
1. 需要磁盘
2. 需要清理策略
3. 隐私要求更高
```

------

## **10.3 Relay 接口设计**

### **创建中继任务**

```http
POST /api/relay/sessions
```

请求：

```json
{
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "files": [
    {
      "fileId": "file-001",
      "fileName": "video.mp4",
      "fileSize": 1887436800,
      "sha256": "xxx"
    }
  ]
}
```

响应：

```json
{
  "relaySessionId": "relay-001",
  "uploadUrl": "https://relay.airlink.app/upload/relay-001",
  "downloadUrl": "https://relay.airlink.app/download/relay-001",
  "token": "relay-temp-token",
  "expiresAt": 1778326800000
}
```

------

### **上传到 Relay**

```http
POST /upload/{relaySessionId}
Authorization: Bearer relay-temp-token
Content-Type: application/octet-stream
```

Header：

```http
Transfer-Id: transfer-001
File-Id: file-001
Chunk-Index: 0
```

------

### **接收端下载**

```http
GET /download/{relaySessionId}
Authorization: Bearer relay-temp-token
```

------

## **10.4 Relay 分片上传**

为了断点续传和失败重试，Relay 最好也使用分片：

```text
chunkSize = 2 MB ~ 8 MB
```

推荐：

```text
移动端：2 MB
桌面端：4 MB / 8 MB
```

接口：

```http
PUT /api/relay/sessions/{sessionId}/files/{fileId}/chunks/{chunkIndex}
```

查询已上传分片：

```http
GET /api/relay/sessions/{sessionId}/files/{fileId}/chunks
```

响应：

```json
{
  "completedChunks": [0, 1, 2, 3, 4]
}
```

------

# **11. 对象存储中转方案**

## **11.1 使用场景**

对象存储适合：

```text
1. 接收方离线
2. 大文件需要稳定传输
3. 发送方和接收方无法同时在线
4. Relay 成本太高
5. 需要断点续传
```

可以接入：

```text
阿里云 OSS
腾讯云 COS
七牛云 Kodo
AWS S3
Cloudflare R2
MinIO 自建
```

------

## **11.2 对象存储转发流程**

```text
1. 设备 A 请求创建 storage transfer
2. 服务端生成预签名上传 URL
3. 设备 A 分片上传到对象存储
4. 上传完成后通知服务端
5. 服务端通过 WebSocket 通知设备 B
6. 设备 B 使用预签名下载 URL 下载文件
7. 下载完成后通知服务端
8. 服务端删除临时对象，或者等待过期策略清理
```

------

## **11.3 预签名 URL**

客户端不应该持有对象存储永久密钥。

正确做法：

```text
客户端 → AirLink 服务端 → 获取临时上传 URL
客户端 → 对象存储 → 上传文件
```

服务端返回：

```json
{
  "uploadId": "upload-001",
  "objectKey": "transfers/user-a/transfer-001/file-001",
  "uploadUrls": [
    {
      "partNumber": 1,
      "url": "https://oss.xxx.com/xxx?signature=xxx"
    }
  ],
  "expiresAt": 1778326800000
}
```

------

## **11.4 对象存储数据生命周期**

需要设置自动清理：

```text
未完成上传：24 小时清理
已完成但未下载：7 天清理
已下载完成：立即删除或 24 小时后删除
```

避免存储成本失控。

------

# **12. 统一传输任务模型**

客户端不要让 UI 感知底层是 LAN、P2P、Relay 还是 OSS。

统一用一个模型：

```dart
class TransferTask {
  final String transferId;
  final String fromDeviceId;
  final String toDeviceId;
  final TransferMode mode;
  final TransferStatus status;
  final List<TransferFile> files;
  final int totalBytes;
  final int transferredBytes;
  final double speedBytesPerSecond;
  final DateTime createdAt;
  final String? errorMessage;

  TransferTask({
    required this.transferId,
    required this.fromDeviceId,
    required this.toDeviceId,
    required this.mode,
    required this.status,
    required this.files,
    required this.totalBytes,
    required this.transferredBytes,
    required this.speedBytesPerSecond,
    required this.createdAt,
    this.errorMessage,
  });
}
```

状态：

```dart
enum TransferStatus {
  preparing,
  checkingLan,
  connectingP2p,
  waitingAccept,
  transferring,
  paused,
  success,
  failed,
  canceled,
  fallbackToRelay,
  fallbackToStorage,
}
```

------

# **13. 客户端模块设计**

建议新增几个模块。

```text
lib/
├── services/
│   ├── discovery/
│   │   ├── lan_discovery_service.dart
│   │   └── mdns_discovery_service.dart
│   │
│   ├── signaling/
│   │   ├── signaling_client.dart
│   │   └── signaling_message.dart
│   │
│   ├── p2p/
│   │   ├── p2p_connection_manager.dart
│   │   ├── webrtc_transport.dart
│   │   └── data_channel_file_sender.dart
│   │
│   ├── relay/
│   │   ├── relay_transfer_client.dart
│   │   └── relay_session.dart
│   │
│   ├── storage_transfer/
│   │   ├── object_storage_client.dart
│   │   └── multipart_uploader.dart
│   │
│   └── transfer/
│       ├── transfer_manager.dart
│       ├── transfer_strategy.dart
│       └── transfer_task.dart
```

------

## **13.1 TransferManager**

职责：

```text
1. 创建传输任务
2. 选择传输模式
3. 管理状态机
4. 处理降级
5. 统一通知 UI 进度
```

伪代码：

```dart
class TransferManager {
  Future<void> sendFiles({
    required DeviceInfo target,
    required List<LocalFile> files,
  }) async {
    final task = createTask(target, files);

    updateStatus(task, TransferStatus.checkingLan);

    final lanAvailable = await lanTransport.canConnect(target);

    if (lanAvailable) {
      await lanTransport.send(task);
      return;
    }

    updateStatus(task, TransferStatus.connectingP2p);

    try {
      final p2pConnected = await p2pTransport.connect(
        targetDeviceId: target.deviceId,
        timeout: const Duration(seconds: 12),
      );

      if (p2pConnected) {
        await p2pTransport.send(task);
        return;
      }
    } catch (_) {
      // ignore and fallback
    }

    updateStatus(task, TransferStatus.fallbackToRelay);

    try {
      final relayReady = await relayTransport.prepare(task);
      if (relayReady) {
        await relayTransport.send(task);
        return;
      }
    } catch (_) {
      // ignore and fallback
    }

    updateStatus(task, TransferStatus.fallbackToStorage);
    await storageTransport.send(task);
  }
}
```

------

## **13.2 TransferStrategy**

策略选择可以独立封装：

```dart
class TransferStrategy {
  Future<TransferMode> decide({
    required DeviceInfo target,
    required List<LocalFile> files,
    required NetworkContext network,
  }) async {
    if (target.lanReachable) {
      return TransferMode.lanDirect;
    }

    if (target.online && filesTotalSize(files) < 2 * 1024 * 1024 * 1024) {
      return TransferMode.p2pDirect;
    }

    if (target.online) {
      return TransferMode.relay;
    }

    return TransferMode.objectStorage;
  }
}
```

注意：

实际不要只 `return` 一个模式，而是要支持 fallback 链：

```dart
class TransferPlan {
  final List<TransferMode> fallbackChain;
}

TransferPlan(
  fallbackChain: [
    TransferMode.lanDirect,
    TransferMode.p2pDirect,
    TransferMode.relay,
    TransferMode.objectStorage,
  ],
);
```

------

# **14. 服务端模块设计**

## **14.1 服务端组成**

```text
AirLink Server
├── API Gateway
├── Auth Service
├── Device Service
├── Signaling Service
├── Transfer Service
├── Relay Service
├── Object Storage Adapter
└── Admin / Metrics
```

------

## **14.2 Auth Service**

负责：

```text
1. 用户登录
2. token 签发
3. 多设备绑定
4. 设备授权
```

MVP 可以先弱化账号，使用：

```text
设备配对码
+
设备 token
```

正式版可以加入：

```text
邮箱登录
Apple 登录
Google 登录
手机号登录
```

------

## **14.3 Device Service**

保存设备：

```sql
CREATE TABLE devices (
    id BIGINT PRIMARY KEY AUTO_INCREMENT,
    user_id BIGINT NOT NULL,
    device_id VARCHAR(64) NOT NULL,
    device_name VARCHAR(128) NOT NULL,
    platform VARCHAR(32) NOT NULL,
    public_key TEXT,
    last_public_ip VARCHAR(64),
    last_lan_ips TEXT,
    nat_type VARCHAR(32),
    online BOOLEAN DEFAULT FALSE,
    last_seen TIMESTAMP,
    created_at TIMESTAMP,
    updated_at TIMESTAMP
);
```

------

## **14.4 Signaling Service**

可以使用：

```text
WebSocket
```

技术栈推荐：

```text
Node.js + ws / socket.io
Go + gorilla/websocket
Java/Kotlin + Netty / Spring WebFlux
```

你如果偏移动开发出身，想快速落地：

```text
Node.js + WebSocket
```

如果想要高性能和低资源占用：

```text
Go + WebSocket
```

------

## **14.5 Transfer Service**

保存传输任务：

```sql
CREATE TABLE transfer_tasks (
    id BIGINT PRIMARY KEY AUTO_INCREMENT,
    transfer_id VARCHAR(64) NOT NULL,
    from_user_id BIGINT NOT NULL,
    from_device_id VARCHAR(64) NOT NULL,
    to_user_id BIGINT NOT NULL,
    to_device_id VARCHAR(64) NOT NULL,
    mode VARCHAR(32),
    status VARCHAR(32),
    total_size BIGINT,
    transferred_size BIGINT,
    file_count INT,
    created_at TIMESTAMP,
    updated_at TIMESTAMP
);
```

文件表：

```sql
CREATE TABLE transfer_files (
    id BIGINT PRIMARY KEY AUTO_INCREMENT,
    transfer_id VARCHAR(64) NOT NULL,
    file_id VARCHAR(64) NOT NULL,
    file_name VARCHAR(512) NOT NULL,
    file_size BIGINT NOT NULL,
    mime_type VARCHAR(128),
    sha256 VARCHAR(128),
    object_key VARCHAR(1024),
    created_at TIMESTAMP
);
```

------

# **15. NAT 类型检测**

## **15.1 为什么需要 NAT 检测**

不同 NAT 类型对 P2P 成功率影响很大。

常见类型：

```text
Full Cone NAT
Restricted Cone NAT
Port Restricted Cone NAT
Symmetric NAT
```

最难穿透的是：

```text
Symmetric NAT
```

如果双方都是 Symmetric NAT，P2P 直连成功率很低，需要快速切 Relay。

------

## **15.2 检测方式**

客户端通过 STUN 服务检测公网映射。

结果上报给服务端：

```json
{
  "deviceId": "device-a",
  "publicIp": "8.8.8.8",
  "publicPort": 45678,
  "natType": "symmetric",
  "localIps": [
    "192.168.1.20"
  ]
}
```

服务端可以根据 NAT 类型优化策略：

```text
如果任意一方 symmetric NAT：
P2P 尝试时间缩短到 5 秒
更快降级到 Relay

如果双方 NAT 友好：
P2P 尝试 12 秒
```

------

# **16. 文件分片与断点续传**

不管是 P2P、Relay 还是对象存储，都建议统一使用分片模型。

## **16.1 分片参数**

```text
P2P DataChannel：64 KB ~ 256 KB
Relay HTTP：2 MB ~ 8 MB
Object Storage：5 MB ~ 16 MB
```

对象存储 multipart 一般有最小分片要求，常见是 5 MB 起步。

------

## **16.2 Chunk 模型**

```dart
class FileChunk {
  final String transferId;
  final String fileId;
  final int chunkIndex;
  final int offset;
  final int size;
  final String? sha256;
}
```

------

## **16.3 断点续传流程**

```text
1. 发送方创建 transferId
2. 接收方检查本地是否有同 transferId 的临时记录
3. 接收方返回已完成 chunks
4. 发送方跳过已完成 chunks
5. 继续发送未完成 chunks
6. 全部完成后校验整文件 sha256
7. 成功后提交完成
```

------

# **17. 加密设计**

## **17.1 基础原则**

即使走 Relay 或对象存储，服务端也尽量不要看到明文文件。

推荐：

```text
端到端加密
```

也就是：

```text
发送方本地加密
服务端只保存密文
接收方本地解密
```

------

## **17.2 设备密钥**

每个设备首次启动生成：

```text
X25519 key pair
```

保存：

```text
Android：Keystore
iOS：Keychain
macOS：Keychain
Windows：DPAPI / Credential Manager
```

设备公钥同步到服务端。

------

## **17.3 会话密钥**

每次传输生成随机文件密钥：

```text
fileKey = random 256-bit key
```

使用接收方设备公钥加密：

```text
encryptedFileKey = encrypt(fileKey, receiverPublicKey)
```

文件分片使用：

```text
AES-256-GCM
或者
ChaCha20-Poly1305
```

每个 chunk 使用独立 nonce。

------

## **17.4 加密后的传输元数据**

```json
{
  "transferId": "transfer-001",
  "fileId": "file-001",
  "fileNameEncrypted": "base64",
  "fileSize": 1887436800,
  "encryptedFileKey": "base64",
  "algorithm": "AES-256-GCM",
  "chunkSize": 4194304,
  "sha256Cipher": "xxx"
}
```

MVP 可以先只加密内容，不加密文件名。正式版建议文件名也加密。

------

# **18. 接收确认与权限**

## **18.1 局域网陌生设备**

保持现在逻辑：

```text
陌生设备 → 必须接收方确认
信任设备 → 可以自动接收
```

## **18.2 远程设备**

远程传输必须有身份关系：

```text
同账号设备
或者
已配对设备
或者
临时分享码
```

不允许任意公网设备通过 deviceId 发文件。

------

## **18.3 远程文件发送流程**

```text
1. A 选择 B 发送
2. 服务端确认 A 是否有权限给 B 发送
3. B 在线则弹窗确认
4. B 接受后开始建连
5. B 拒绝则任务结束
```

------

# **19. 用户体验设计**

## **19.1 UI 不直接暴露复杂技术**

用户不需要看到：

```text
STUN
TURN
NAT
Relay
ICE Candidate
```

推荐显示：

```text
正在寻找最快连接...
正在直连设备...
已建立高速连接
直连失败，已切换安全通道
正在上传临时文件...
对方离线，已生成临时传输
```

------

## **19.2 传输模式提示**

可以在详情页显示：

```text
传输方式：局域网直连
传输方式：远程直连
传输方式：安全中继
传输方式：临时云端转发
```

------

## **19.3 设置项**

增加：

```text
远程传输
- 允许远程设备发现我
- 仅允许已信任设备发送
- 允许使用公网中继
- 允许使用临时云端转发
- 移动网络下传输提醒
- 单文件最大上传限制
```

------

# **20. 成本控制**

## **20.1 成本从低到高**

```text
LAN_DIRECT：几乎无成本
P2P_DIRECT：信令成本很低
Relay：带宽成本高
ObjectStorage：存储 + 下行流量成本
```

------

## **20.2 成本策略**

可以设置：

```text
免费用户：
- 局域网无限制
- P2P 远程不限或较高限制
- Relay 每月 1GB
- 对象存储临时转发每月 1GB

Pro 用户：
- 更高 Relay 流量
- 更长文件保存时间
- 更大单文件限制
```

注意：

AirLink 的核心卖点最好还是：

```text
局域网免费高速
远程传输作为增值能力
```

------

# **21. 推荐开发路线**

## **第一阶段：保持纯局域网 MVP**

目标：

```text
同 Wi-Fi 下稳定互传
```

实现：

```text
UDP / mDNS
HTTP Stream
多文件
历史记录
信任设备
```

暂时不做公网。

------

## **第二阶段：账号与设备体系**

目标：

```text
让用户的多台设备能远程识别
```

实现：

```text
账号登录
设备绑定
设备在线状态
WebSocket 长连接
设备列表云同步
```

------

## **第三阶段：WebRTC P2P**

目标：

```text
非局域网在线设备之间远程直传
```

实现：

```text
Signaling Server
STUN
WebRTC PeerConnection
DataChannel 文件分片
P2P 失败检测
```

------

## **第四阶段：TURN / Relay**

目标：

```text
P2P 失败也能传
```

实现：

```text
TURN Server
Relay HTTP Server
流式转发
临时 Token
限速限流
```

------

## **第五阶段：对象存储转发**

目标：

```text
支持离线传输和大文件稳定转发
```

实现：

```text
预签名 URL
Multipart Upload
临时文件过期
下载完成删除
端到端加密
```

------

# **22. 服务器部署建议**

## **22.1 最小部署**

适合早期测试：

```text
1 台云服务器
- API Server
- WebSocket Signaling
- coturn
- Relay Server
- PostgreSQL / MySQL
- Redis
```

配置：

```text
2 核 4G 起步
带宽 5M ~ 10M 测试
```

------

## **22.2 正式部署**

```text
API Server：多实例
Signaling Server：多实例
Relay Server：按地区部署
TURN Server：按地区部署
Redis：在线状态 / WebSocket 路由
MySQL/PostgreSQL：业务数据
对象存储：OSS / COS / S3 / R2
CDN：可选
```

------

# **23. 技术选型建议**

## **23.1 客户端**

```text
Flutter
flutter_webrtc
web_socket_channel
dio
crypto
path_provider
file_picker
permission_handler
```

------

## **23.2 服务端**

你可以选择：

### **方案 A：Node.js**

适合快速开发。

```text
NestJS
WebSocket Gateway
Prisma
Redis
MySQL/PostgreSQL
coturn
MinIO / OSS / COS
```

### **方案 B：Go**

适合高性能和网络服务。

```text
Gin / Fiber
gorilla/websocket
Redis
PostgreSQL
coturn
MinIO / OSS / COS
```

### **方案 C：Kotlin / Java**

适合你熟悉 Android 体系后转服务端。

```text
Spring Boot
Spring WebFlux
Netty
Redis
MySQL
coturn
OSS / COS
```

推荐你个人项目先用：

```text
Node.js NestJS
+
Redis
+
PostgreSQL
+
coturn
+
MinIO
```

原因是开发快，生态成熟，WebSocket 和对象存储接入简单。

------

# **24. 关键接口汇总**

## **24.1 设备上线**

```http
POST /api/devices/register
{
  "deviceId": "device-a",
  "deviceName": "Brin 的 MacBook",
  "platform": "macos",
  "publicKey": "base64"
}
```

------

## **24.2 获取设备列表**

```http
GET /api/devices
```

响应：

```json
{
  "devices": [
    {
      "deviceId": "device-b",
      "deviceName": "iPhone 15 Pro",
      "platform": "ios",
      "online": true,
      "lanIps": ["192.168.1.102"],
      "natType": "restricted"
    }
  ]
}
```

------

## **24.3 创建传输任务**

```http
POST /api/transfers
{
  "toDeviceId": "device-b",
  "files": [
    {
      "fileName": "video.mp4",
      "fileSize": 1887436800,
      "sha256": "xxx"
    }
  ]
}
```

------

## **24.4 发送传输请求信令**

```json
{
  "type": "transfer_request",
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "payload": {
    "files": [
      {
        "fileName": "video.mp4",
        "fileSize": 1887436800
      }
    ]
  }
}
```

------

## **24.5 P2P Offer**

```json
{
  "type": "p2p_offer",
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "payload": {
    "sdp": "..."
  }
}
```

------

## **24.6 P2P Candidate**

```json
{
  "type": "p2p_candidate",
  "transferId": "transfer-001",
  "fromDeviceId": "device-a",
  "toDeviceId": "device-b",
  "payload": {
    "candidate": "...",
    "sdpMid": "0",
    "sdpMLineIndex": 0
  }
}
```

------

## **24.7 创建 Relay Session**

```http
POST /api/relay/sessions
```

------

## **24.8 创建对象存储上传**

```http
POST /api/storage/uploads
```

------

# **25. 风险与注意事项**

## **25.1 P2P 成功率不可保证**

P2P 不是 100% 成功，尤其是：

```text
公司网络
校园网
运营商 NAT
双对称 NAT
防火墙严格网络
```

所以必须设计 fallback。

------

## **25.2 Relay 成本很高**

公网中继意味着：

```text
上传流量 + 下载流量
```

如果用户传 1GB 文件，你的服务器可能承担接近 2GB 流量。

要做：

```text
流量限额
会员策略
文件大小限制
限速
地区部署
成本监控
```

------

## **25.3 iOS 后台能力有限**

iOS 不适合长时间后台 P2P 传大文件。

建议提示：

```text
大文件传输期间请保持 AirLink 打开
```

------

## **25.4 对象存储隐私**

对象存储一定要：

```text
临时 URL
短有效期
私有 Bucket
端到端加密
自动删除
```

------

# **26. 最推荐的最终方案**

AirLink 混合传输建议采用：

```text
局域网：
UDP / mDNS + HTTP Stream

远程在线：
WebSocket Signaling + WebRTC DataChannel P2P

P2P 失败：
TURN / Relay 中继

离线或超大文件：
对象存储 Multipart Upload + 预签名 URL

安全：
设备公钥 + 会话密钥 + 端到端加密
```

------

# **27. 最小可实现版本**

如果你现在准备进入编码，不建议一步到位全部做完。

推荐下一阶段这样拆：

## **当前阶段**

```text
只做局域网：
UDP 发现 + HTTP 直传
```

## **下个阶段**

```text
加账号设备体系：
设备登录
设备在线状态
WebSocket 信令
```

## **再下个阶段**

```text
接入 WebRTC：
两台非局域网在线设备可以 P2P 发一个小文件
```

## **再下个阶段**

```text
P2P 失败后走 Relay
```

## **最后阶段**

```text
对象存储 + 离线文件转发 + 端到端加密
```

这样项目风险最低，不会一开始就陷入 NAT、TURN、对象存储、账号体系这些复杂问题里。