import 'dart:async';

import 'package:airlink/services/app_settings/app_settings.dart';
import 'package:airlink/services/device_discovery/device_discovery.dart';
import 'package:airlink/services/device_discovery/discovered_device.dart';
import 'package:airlink/services/device_identity/device_identity.dart';
import 'package:airlink/services/file_transfer/file_transfer.dart';
import 'package:airlink/services/file_transfer/selected_transfer_file.dart';
import 'package:airlink/services/local_server/local_transfer_server.dart';
import 'package:airlink/services/transfer_history/transfer_history.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

void main() {
  runApp(const AirLinkApp());
}

const _ink = Color(0xFF111A33);
const _muted = Color(0xFF748199);
const _line = Color(0xFFE5EAF3);
const _surface = Color(0xFFF7FAFF);
const _blue = Color(0xFF1F73F1);
const _green = Color(0xFF23C16B);
const _red = Color(0xFFFF4D5D);

// 主导航的四个一级页面。桌面端用侧边栏展示，移动端用底部导航展示。
enum AirTab { devices, transfers, history, settings }

// 一级页面内的二级流程页，例如从设备列表进入发送页、从传输列表进入详情页。
enum FlowPage { main, send, activeTransfer, receive }

// UI 层只关心这三种传输状态，底层的网络错误会被归并到 failed。
enum TransferItemStatus { running, completed, failed }

enum TransferItemDirection { send, receive }

// 当前项目暂时没有接入 arb 文件，这里先用一个轻量级本地化对象集中管理文案。
class AirLinkLocalizations {
  const AirLinkLocalizations(this.locale);

  final Locale locale;

  static const delegate = _AirLinkLocalizationsDelegate();

  static AirLinkLocalizations of(BuildContext context) {
    return Localizations.of<AirLinkLocalizations>(
      context,
      AirLinkLocalizations,
    )!;
  }

  bool get _isChinese => locale.languageCode == 'zh';

  String get devicesTab => _isChinese ? '设备' : 'Devices';
  String get transfersTab => _isChinese ? '传输' : 'Transfers';
  String get historyTab => _isChinese ? '历史' : 'History';
  String get settingsTab => _isChinese ? '设置' : 'Settings';
}

class _AirLinkLocalizationsDelegate
    extends LocalizationsDelegate<AirLinkLocalizations> {
  const _AirLinkLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      const ['zh', 'en'].contains(locale.languageCode);

  @override
  Future<AirLinkLocalizations> load(Locale locale) {
    return SynchronousFuture(AirLinkLocalizations(locale));
  }

  @override
  bool shouldReload(_AirLinkLocalizationsDelegate old) => false;
}

class AirLinkApp extends StatefulWidget {
  const AirLinkApp({super.key});

  @override
  State<AirLinkApp> createState() => _AirLinkAppState();
}

class _AirLinkAppState extends State<AirLinkApp> {
  // Service 层对象负责和平台、网络、文件系统打交道；State 只做流程编排和 UI 状态同步。
  final _discovery = DeviceDiscoveryService();
  final _fileTransfer = FileTransferService();
  final _localServer = LocalTransferServer();
  final _settingsStore = AppSettingsStore();
  final _historyStore = TransferHistoryStore();
  final _identityStore = DeviceIdentityStore();

  // 这些 key 让非 Widget 回调也能弹出确认框和 SnackBar，例如收到远端传输请求时。
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

  // 长生命周期的 stream 订阅必须在 dispose 里释放，否则热重载或页面销毁后仍会回调 setState。
  StreamSubscription<DiscoveredDevice>? _deviceSubscription;
  StreamSubscription<ReceivedFileInfo>? _receivedFileSubscription;
  StreamSubscription<IncomingTransferRequest>? _transferRequestSubscription;

  // 页面路由状态：tab 控制一级导航，flow 控制当前 tab 内部展示哪个流程页。
  AirTab _tab = AirTab.devices;
  FlowPage _flow = FlowPage.main;

  // 发送流程状态：选择的目标设备、文件队列、进度和错误信息都在这里集中维护。
  DeviceItem _selectedDevice = _defaultLocalDevice;
  SelectedTransferFile? _selectedFile;
  List<SelectedTransferFile> _selectedFiles = const [];
  TransferProgress? _transferProgress;
  String _transferStatus = 'idle';
  String? _transferError;

  // 当前会话中的传输列表。完成/失败后会异步写入 TransferHistoryStore。
  List<TransferItem> _transfers = const [];
  int _transferFilterIndex = 0;
  String? _activeTransferId;

  // 设备发现状态：包含本机、附近设备、搜索词和网络探测状态。
  DeviceItem _localDevice = _defaultLocalDevice;
  List<DeviceItem> _devices = const [_defaultLocalDevice];
  String _networkLabel = '正在检测网络';
  String _searchQuery = '';
  bool _discovering = true;
  bool _discoverySupported = true;

  // 接收与安全设置。启动时从 AppSettingsStore 读取，变更后立即落盘。
  bool _autoReceive = true;
  bool _askBeforeReceive = true;
  bool _trustReceive = false;
  bool _encrypt = false;
  String? _saveDirectory;
  AppSettings _settings = const AppSettings();

  // 已信任的设备身份，用于“信任设备自动接收”和端到端加密身份展示。
  List<TrustedDeviceIdentity> _trustedIdentities = const [];

  @override
  void initState() {
    super.initState();
    // 历史记录不影响启动主流程，所以单独加载；发现服务和接收服务随后串行启动。
    _loadTransferHistory();
    unawaited(_loadSettingsAndStartServices());
  }

  @override
  void dispose() {
    _deviceSubscription?.cancel();
    _receivedFileSubscription?.cancel();
    _transferRequestSubscription?.cancel();
    _discovery.dispose();
    _localServer.dispose();
    super.dispose();
  }

  void _openTab(AirTab tab) {
    setState(() {
      _tab = tab;
      _flow = FlowPage.main;
    });
  }

  void _openSend(DeviceItem device) {
    if (device.local) return;
    setState(() {
      _selectedDevice = device;
      _selectedFile = null;
      _selectedFiles = const [];
      _transferProgress = null;
      _transferStatus = 'idle';
      _transferError = null;
      _activeTransferId = null;
      _flow = FlowPage.send;
      _tab = AirTab.transfers;
    });
  }

  Future<void> _startLocalServer() async {
    try {
      await _localServer.start(port: 53318);
      // 本地服务会同时暴露接收请求流和文件完成流：请求流负责授权，完成流负责更新 UI。
      _transferRequestSubscription = _localServer.incomingRequests.listen(
        _handleIncomingTransferRequest,
      );
      _receivedFileSubscription = _localServer.receivedFiles.listen((file) {
        if (!mounted) return;
        final item = TransferItem(
          id: 'receive-${DateTime.now().microsecondsSinceEpoch}',
          file: file.fileName,
          peer: file.sourceIp,
          direction: TransferItemDirection.receive,
          status: TransferItemStatus.completed,
          transferredBytes: file.size,
          totalBytes: file.size,
          speedBytesPerSecond: 0,
          updatedAt: DateTime.now(),
        );
        setState(() {
          _transfers = [item, ..._transfers];
        });
        unawaited(_recordFinishedTransfer(item));
        _showSnackBar('已接收 ${file.fileName}，保存到 ${file.path}');
      });
    } catch (error) {
      if (!mounted) return;
      _showSnackBar('本地接收服务启动失败：$error');
    }
  }

  Future<void> _handleIncomingTransferRequest(
    IncomingTransferRequest request,
  ) async {
    // 这里是接收文件的“闸门”：根据设置决定自动接收、弹窗确认还是直接拒绝。
    if (!mounted) {
      _localServer.respondToRequest(request.id, accepted: false);
      return;
    }

    if (!_autoReceive) {
      _localServer.respondToRequest(request.id, accepted: false);
      _showSnackBar('已拒绝 ${request.fileName}：接收文件已关闭');
      return;
    }

    final trustedSource = _isTrustedSource(request);
    if (_trustReceive && trustedSource) {
      _localServer.respondToRequest(request.id, accepted: true);
      _showSnackBar('已自动接收信任设备的文件：${request.fileName}');
      return;
    }

    if (!_askBeforeReceive) {
      _localServer.respondToRequest(request.id, accepted: false);
      _showSnackBar('已拒绝 ${request.fileName}：陌生设备需要手动确认');
      return;
    }

    final dialogContext = _navigatorKey.currentContext;
    if (dialogContext == null) {
      _localServer.respondToRequest(request.id, accepted: false);
      _showSnackBar('无法显示接收确认，请保持 AirLink 在前台');
      return;
    }

    bool? accepted;
    try {
      // 接收请求来自 stream 回调，不一定有当前页面 context，所以使用全局 navigatorKey。
      accepted = await showDialog<bool>(
        context: dialogContext,
        barrierDismissible: false,
        builder: (context) {
          return AlertDialog(
            title: const Text('文件接收请求'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  request.fileName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                Text('大小：${formatBytes(request.size)}'),
                const SizedBox(height: 6),
                Text('来源：${request.sourceIp}'),
                const SizedBox(height: 6),
                Text('传输保护：${request.encrypted ? 'AES-GCM 端到端加密' : '授权令牌'}'),
                if (request.sourceIdentityFingerprint != null) ...[
                  const SizedBox(height: 6),
                  Text('身份指纹：${request.sourceIdentityFingerprint}'),
                ],
                if (request.encrypted && !request.identityVerified) ...[
                  const SizedBox(height: 6),
                  const Text('身份签名：未验证'),
                ],
              ],
            ),
            actions: [
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(
                  request.identityVerified && !trustedSource ? '接收并信任' : '接收',
                ),
              ),
            ],
          );
        },
      );
    } catch (error) {
      _localServer.respondToRequest(request.id, accepted: false);
      _showSnackBar('接收确认弹窗打开失败：$error');
      return;
    }

    _localServer.respondToRequest(request.id, accepted: accepted ?? false);
    if (accepted == true && request.identityVerified && !trustedSource) {
      await _trustIncomingDevice(request);
    }
    if (!mounted) return;
    _showSnackBar(
      accepted == true
          ? '已允许接收 ${request.fileName}'
          : '已拒绝接收 ${request.fileName}',
    );
  }

  bool _isTrustedSource(IncomingTransferRequest request) {
    if (!request.identityVerified) return false;
    final sourcePublicKey = request.sourceIdentityPublicKey;
    if (sourcePublicKey == null || sourcePublicKey.isEmpty) return false;
    return _trustedIdentities.any((device) {
      return device.publicKeyBase64 == sourcePublicKey ||
          normalizeFingerprint(device.fingerprint) ==
              normalizeFingerprint(request.sourceIdentityFingerprint ?? '');
    });
  }

  Future<void> _trustIncomingDevice(IncomingTransferRequest request) async {
    final publicKey = request.sourceIdentityPublicKey;
    final fingerprint = request.sourceIdentityFingerprint;
    if (publicKey == null || publicKey.isEmpty || fingerprint == null) return;

    // 只有签名验证通过的请求才会走到这里，保存后后续可自动识别为可信设备。
    final trusted = TrustedDeviceIdentity(
      deviceId: request.sourceDeviceId ?? 'airlink-peer-$fingerprint',
      deviceName: request.sourceDeviceName ?? request.sourceIp,
      publicKeyBase64: publicKey,
      fingerprint: fingerprint,
      trustedAt: DateTime.now(),
      lastIp: request.sourceIp,
    );
    try {
      await _identityStore.trustDevice(trusted);
      final trustedDevices = await _identityStore.loadTrustedDevices();
      if (!mounted) return;
      setState(() {
        _trustedIdentities = trustedDevices;
        _devices = [
          for (final device in _devices)
            device.identityPublicKey == publicKey
                ? device.copyWith(trusted: true)
                : device,
        ];
      });
    } catch (_) {
      _showSnackBar('可信设备保存失败，请稍后重试');
    }
  }

  Future<void> _untrustDevice(TrustedDeviceIdentity device) async {
    try {
      await _identityStore.untrustDevice(device.publicKeyBase64);
      final trustedDevices = await _identityStore.loadTrustedDevices();
      if (!mounted) return;
      setState(() {
        _trustedIdentities = trustedDevices;
        _devices = [
          for (final item in _devices)
            item.identityPublicKey == device.publicKeyBase64 ||
                    normalizeFingerprint(item.identityFingerprint ?? '') ==
                        normalizeFingerprint(device.fingerprint)
                ? item.copyWith(trusted: false)
                : item,
        ];
      });
      _showSnackBar('已移除可信设备 ${device.deviceName}');
    } catch (_) {
      _showSnackBar('移除可信设备失败，请稍后重试');
    }
  }

  void _clearFinishedTransfers() {
    setState(() {
      _transfers = _transfers
          .where((item) => item.status == TransferItemStatus.running)
          .toList();
      _transferFilterIndex = 0;
    });
    unawaited(_historyStore.clear().catchError((_) {}));
    _showSnackBar('已清理历史记录');
  }

  void _showSnackBar(String message) {
    void show() {
      if (!mounted) return;
      _scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(message)),
      );
    }

    final messenger = _scaffoldMessengerKey.currentState;
    if (messenger == null) {
      // 应用刚启动时 ScaffoldMessenger 可能还没挂载，延迟到首帧后再展示提示。
      WidgetsBinding.instance.addPostFrameCallback((_) => show());
      return;
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  void _openActiveTransfer() {
    final running = _transfers.where((item) => item.active).firstOrNull;
    setState(() {
      _activeTransferId = running?.id ?? _activeTransferId;
      _flow = FlowPage.activeTransfer;
    });
  }

  void _openTransferItem(TransferItem item) {
    setState(() {
      _activeTransferId = item.id;
      _flow = FlowPage.activeTransfer;
      _tab = AirTab.transfers;
    });
  }

  void _openReceive() {
    setState(() => _flow = FlowPage.receive);
  }

  void _goBack() {
    setState(() {
      _flow = FlowPage.main;
      if (_tab == AirTab.transfers) {
        _tab = AirTab.devices;
      }
    });
  }

  Future<void> _loadSettingsAndStartServices() async {
    try {
      // 身份信息用于端到端加密和可信设备判断；加载失败不阻止基础局域网传输。
      final identity = await _identityStore.loadOrCreate();
      final trusted = await _identityStore.loadTrustedDevices();
      if (!mounted) return;
      setState(() {
        _trustedIdentities = trusted;
      });
      _discovery.updateIdentity(identity);
      _localServer.updateIdentity(identity);
    } catch (_) {
      // Identity improves E2EE trust, but LAN discovery can still start.
    }

    try {
      // 设置要先同步给 discovery/server，避免广播旧设备名或保存到旧目录。
      final settings = await _settingsStore.load();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _autoReceive = settings.autoReceive;
        _askBeforeReceive = settings.askBeforeReceive;
        _trustReceive = settings.trustReceive;
        _encrypt = settings.encrypt;
        _saveDirectory = settings.saveDirectory;
      });
      _discovery.updateDeviceName(settings.deviceName);
      _localServer.updateDeviceName(settings.deviceName);
      _localServer.updateSaveDirectory(settings.saveDirectory);
    } catch (_) {
      // Settings are optional; defaults are enough to keep LAN transfer usable.
    }

    if (!mounted) return;
    await _startDiscovery();
    await _startLocalServer();
  }

  void _saveSettings(AppSettings settings) {
    _settings = settings;
    unawaited(_settingsStore.save(settings).catchError((_) {}));
  }

  void _setAutoReceive(bool value) {
    setState(() => _autoReceive = value);
    _saveSettings(_settings.copyWith(autoReceive: value));
  }

  void _setAskBeforeReceive(bool value) {
    setState(() => _askBeforeReceive = value);
    _saveSettings(_settings.copyWith(askBeforeReceive: value));
  }

  void _setTrustReceive(bool value) {
    setState(() => _trustReceive = value);
    _saveSettings(_settings.copyWith(trustReceive: value));
  }

  void _setEncrypt(bool value) {
    setState(() => _encrypt = value);
    _saveSettings(_settings.copyWith(encrypt: value));
  }

  Future<void> _chooseSaveDirectory(BuildContext context) async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择接收文件保存位置',
      initialDirectory: _saveDirectory,
    );
    final nextPath = path?.trim();
    if (nextPath == null || nextPath.isEmpty || !mounted) return;

    _localServer.updateSaveDirectory(nextPath);
    setState(() => _saveDirectory = nextPath);
    _saveSettings(_settings.copyWith(saveDirectory: nextPath));
    _showSnackBar('保存路径已更新');
  }

  void _resetSaveDirectory() {
    _localServer.updateSaveDirectory(null);
    setState(() => _saveDirectory = null);
    _saveSettings(_settings.copyWith(clearSaveDirectory: true));
    _showSnackBar('已恢复默认保存路径');
  }

  Future<void> _showRenameDeviceDialog(BuildContext context) async {
    final nextName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDeviceDialog(initialName: _localDevice.name),
    );

    if (nextName == null || !mounted) return;

    _discovery.updateDeviceName(nextName);
    _localServer.updateDeviceName(nextName);
    _saveSettings(_settings.copyWith(deviceName: nextName));
    setState(() {
      _localDevice = _localDevice.copyWith(name: nextName);
      _devices = _upsertDevice(_devices, _localDevice);
    });
    await _discovery.announceNow();
    _showSnackBar('设备名称已更新为 $nextName');
  }

  Future<void> _loadTransferHistory() async {
    try {
      final records = await _historyStore.load();
      if (!mounted) return;
      setState(() {
        // 保留当前运行中的任务，再把已持久化的历史记录接到后面。
        final running = _transfers.where((item) => item.active).toList();
        _transfers = [
          ...running,
          ...records.map(_transferItemFromHistoryRecord),
        ];
      });
    } catch (_) {
      // History is nice-to-have; a corrupt or unavailable history file should
      // not stop device discovery or file transfer.
    }
  }

  Future<void> _startDiscovery() async {
    // start() 返回一次本机快照，devices stream 后续持续推送附近设备变化。
    _deviceSubscription = _discovery.devices.listen(_mergeDiscoveredDevice);
    try {
      final snapshot = await _discovery.start();
      _applyDiscoverySnapshot(snapshot);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _discovering = false;
        _discoverySupported = false;
        _networkLabel = '设备发现不可用';
      });
    }
  }

  Future<void> _refreshDevices() async {
    setState(() => _discovering = true);
    try {
      final snapshot = await _discovery.refresh();
      _applyDiscoverySnapshot(snapshot);
      // 主动广播一次，让同一局域网里的其他 AirLink 客户端也能尽快看到本机。
      await _discovery.announceNow();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _discovering = false;
        _discoverySupported = false;
      });
    }
  }

  Future<void> _showAddDeviceDialog(BuildContext context) async {
    final nameController = TextEditingController(text: '手动设备');
    final ipController = TextEditingController(text: '192.168.1.');
    final formKey = GlobalKey<FormState>();

    final added = await showDialog<DeviceItem>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('添加设备'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: nameController,
                  decoration: const InputDecoration(
                    labelText: '设备名称',
                    hintText: '例如：客厅 Windows',
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return '请输入设备名称';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: ipController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'IP 地址',
                    hintText: '192.168.1.88',
                  ),
                  validator: (value) {
                    final ip = value?.trim() ?? '';
                    final valid = RegExp(
                      r'^((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}'
                      r'(25[0-5]|2[0-4]\d|1?\d?\d)$',
                    ).hasMatch(ip);
                    return valid ? null : '请输入有效 IP 地址';
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (!formKey.currentState!.validate()) return;
                final ip = ipController.text.trim();
                Navigator.of(context).pop(
                  DeviceItem(
                    id: 'manual-$ip',
                    name: nameController.text.trim(),
                    platform: '手动 IP',
                    ip: ip,
                    port: 53318,
                    color: const Color(0xFF64748B),
                    icon: Icons.lan_rounded,
                    manual: true,
                    lastSeen: DateTime.now(),
                  ),
                );
              },
              child: const Text('添加'),
            ),
          ],
        );
      },
    );

    nameController.dispose();
    ipController.dispose();

    if (added == null || !mounted) return;
    setState(() {
      _devices = _upsertDevice(_devices, added);
      _searchQuery = '';
    });
  }

  void _applyDiscoverySnapshot(DiscoverySnapshot snapshot) {
    if (!mounted) return;
    // snapshot 描述本机和当前网络，用它刷新“我的设备”和网络状态文案。
    final localDevice = _deviceFromSnapshot(snapshot);
    setState(() {
      _localDevice = localDevice;
      _networkLabel = snapshot.networkLabel;
      _discoverySupported = snapshot.supported;
      _discovering = false;
      _devices = _upsertDevice(_devices, localDevice);
    });
  }

  void _mergeDiscoveredDevice(DiscoveredDevice device) {
    if (!mounted) return;
    // 发现服务已经过滤 AirLink 广播，这里只负责转换为 UI 模型并补上可信状态。
    final next = _deviceFromDiscovery(device).copyWith(
      trusted: _isTrustedIdentity(
        device.identityPublicKey,
        device.identityFingerprint,
      ),
    );
    setState(() {
      _devices = _upsertDevice(_devices, next);
    });
  }

  bool _isTrustedIdentity(String? publicKey, String? fingerprint) {
    if ((publicKey == null || publicKey.isEmpty) &&
        (fingerprint == null || fingerprint.isEmpty)) {
      return false;
    }
    final normalizedFingerprint = normalizeFingerprint(fingerprint ?? '');
    return _trustedIdentities.any((device) {
      return device.publicKeyBase64 == publicKey ||
          (normalizedFingerprint.isNotEmpty &&
              normalizeFingerprint(device.fingerprint) ==
                  normalizedFingerprint);
    });
  }

  Future<void> _pickTransferFile() async {
    final files = await _fileTransfer.pickFiles();
    if (files.isEmpty || !mounted) return;
    setState(() {
      _selectedFiles = files;
      _selectedFile = files.first;
      _transferProgress = null;
      _transferStatus = 'ready';
      _transferError = null;
    });
  }

  Future<void> _startSelectedTransfer() async {
    var files = _selectedFiles;
    if (files.isEmpty) {
      await _pickTransferFile();
      files = _selectedFiles;
    }
    if (files.isEmpty || !mounted) return;

    var completedCount = 0;
    var failedCount = 0;
    // 多文件发送采用串行队列：一个文件完成或失败后再处理下一个，UI 始终聚焦当前文件。
    for (var index = 0; index < files.length; index++) {
      if (!mounted) return;
      final file = files[index];
      final taskId = 'send-${DateTime.now().microsecondsSinceEpoch}-$index';
      final startedAt = DateTime.now();
      setState(() {
        _flow = FlowPage.activeTransfer;
        _tab = AirTab.transfers;
        _selectedFile = file;
        _activeTransferId = taskId;
        _transferStatus = 'sending';
        _transferError = null;
        _transferProgress = TransferProgress(
          sentBytes: 0,
          totalBytes: file.size,
          speedBytesPerSecond: 0,
        );
        _transfers = [
          TransferItem(
            id: taskId,
            file: file.name,
            peer: _selectedDevice.name,
            direction: TransferItemDirection.send,
            status: TransferItemStatus.running,
            transferredBytes: 0,
            totalBytes: file.size,
            speedBytesPerSecond: 0,
            updatedAt: startedAt,
          ),
          ..._transfers,
        ];
      });

      try {
        await _fileTransfer.sendFile(
          file: file,
          targetIp: _selectedDevice.ip,
          targetPort: _selectedDevice.port,
          encrypted: _encrypt,
          targetIdentityPublicKey: _selectedDevice.identityPublicKey,
          targetIdentityFingerprint: _selectedDevice.identityFingerprint,
          onProgress: (progress) {
            if (!mounted) return;
            setState(() {
              // 底层传回字节级进度，UI 列表和详情页共用同一份 TransferItem 状态。
              _transferProgress = progress;
              _transfers = _updateTransfer(
                _transfers,
                taskId,
                (item) => item.copyWith(
                  transferredBytes: progress.sentBytes,
                  totalBytes: progress.totalBytes,
                  speedBytesPerSecond: progress.speedBytesPerSecond,
                  updatedAt: DateTime.now(),
                ),
              );
            });
          },
        );
        if (!mounted) return;
        completedCount += 1;
        final completedAt = DateTime.now();
        late final TransferItem finishedItem;
        setState(() {
          _transferStatus = index == files.length - 1 ? 'success' : 'sending';
          _transferProgress = TransferProgress(
            sentBytes: file.size,
            totalBytes: file.size,
            speedBytesPerSecond: _transferProgress?.speedBytesPerSecond ?? 0,
          );
          _transfers = _updateTransfer(
            _transfers,
            taskId,
            (item) => item.copyWith(
              status: TransferItemStatus.completed,
              transferredBytes: file.size,
              totalBytes: file.size,
              speedBytesPerSecond: _transferProgress?.speedBytesPerSecond ?? 0,
              updatedAt: completedAt,
            ),
          );
          finishedItem = _transfers.firstWhere((item) => item.id == taskId);
        });
        unawaited(_recordFinishedTransfer(finishedItem));
      } catch (error) {
        if (!mounted) return;
        failedCount += 1;
        final failedAt = DateTime.now();
        late final TransferItem failedItem;
        setState(() {
          _transferStatus = index == files.length - 1 ? 'failed' : 'sending';
          _transferError = error.toString();
          _transfers = _updateTransfer(
            _transfers,
            taskId,
            (item) => item.copyWith(
              status: TransferItemStatus.failed,
              error: error.toString(),
              updatedAt: failedAt,
            ),
          );
          failedItem = _transfers.firstWhere((item) => item.id == taskId);
        });
        unawaited(_recordFinishedTransfer(failedItem));
      }
    }

    if (!mounted) return;
    setState(() {
      _transferStatus = failedCount == 0 ? 'success' : 'failed';
      _transferError = failedCount == 0
          ? null
          : '$failedCount 个文件发送失败，$completedCount 个文件已完成';
    });
    if (files.length > 1) {
      _showSnackBar('队列发送完成：成功 $completedCount，失败 $failedCount');
    }
  }

  List<DeviceItem> _visibleDevices() {
    // 排序规则保证“本机 > 在线设备 > 离线/手动设备”，再按名称稳定排序。
    final devices = [..._devices]
      ..sort((a, b) {
        if (a.local != b.local) return a.local ? -1 : 1;
        if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
        return a.name.compareTo(b.name);
      });

    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) return devices;
    return devices.where((device) {
      return device.name.toLowerCase().contains(query) ||
          device.platform.toLowerCase().contains(query) ||
          device.ip.toLowerCase().contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _scaffoldMessengerKey,
      title: 'AirLink',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: const [
        AirLinkLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: _blue,
          brightness: Brightness.light,
          surface: Colors.white,
        ),
        navigationBarTheme: NavigationBarThemeData(
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            return TextStyle(
              color: states.contains(WidgetState.selected) ? _blue : _muted,
              fontSize: 12,
              fontWeight: states.contains(WidgetState.selected)
                  ? FontWeight.w800
                  : FontWeight.w600,
            );
          }),
        ),
        scaffoldBackgroundColor: _surface,
        textTheme: const TextTheme(
          titleLarge: TextStyle(fontWeight: FontWeight.w800, color: _ink),
          titleMedium: TextStyle(fontWeight: FontWeight.w800, color: _ink),
          bodyMedium: TextStyle(color: _ink),
        ),
      ),
      home: LayoutBuilder(
        builder: (context, constraints) {
          // 用宽度断点切换桌面/移动布局，业务状态和回调保持同一套。
          final isDesktop = constraints.maxWidth >= 820;
          return isDesktop
              ? _DesktopShell(
                  tab: _tab,
                  flow: _flow,
                  devices: _visibleDevices(),
                  localDevice: _localDevice,
                  selectedDevice: _selectedDevice,
                  selectedFile: _selectedFile,
                  selectedFiles: _selectedFiles,
                  transferProgress: _transferProgress,
                  transferStatus: _transferStatus,
                  transferError: _transferError,
                  transfers: _transfers,
                  transferFilterIndex: _transferFilterIndex,
                  networkLabel: _networkLabel,
                  searchQuery: _searchQuery,
                  discovering: _discovering,
                  discoverySupported: _discoverySupported,
                  autoReceive: _autoReceive,
                  askBeforeReceive: _askBeforeReceive,
                  trustReceive: _trustReceive,
                  encrypt: _encrypt,
                  saveDirectory: _saveDirectory,
                  trustedIdentities: _trustedIdentities,
                  onTabSelected: _openTab,
                  onSend: _openSend,
                  onSearchChanged: (value) {
                    setState(() => _searchQuery = value);
                  },
                  onRefreshDevices: _refreshDevices,
                  onAddManualDevice: _showAddDeviceDialog,
                  onPickFile: _pickTransferFile,
                  onStartFileTransfer: _startSelectedTransfer,
                  onStartTransfer: _openActiveTransfer,
                  onOpenTransferItem: _openTransferItem,
                  onTransferFilterChanged: (index) {
                    setState(() => _transferFilterIndex = index);
                  },
                  onReceivePreview: _openReceive,
                  onBack: _goBack,
                  onRenameDevice: _showRenameDeviceDialog,
                  onChooseSaveDirectory: _chooseSaveDirectory,
                  onResetSaveDirectory: _resetSaveDirectory,
                  onUntrustDevice: _untrustDevice,
                  onAutoReceiveChanged: _setAutoReceive,
                  onAskBeforeReceiveChanged: _setAskBeforeReceive,
                  onTrustReceiveChanged: _setTrustReceive,
                  onEncryptChanged: _setEncrypt,
                  onClearHistory: _clearFinishedTransfers,
                )
              : _MobileShell(
                  tab: _tab,
                  flow: _flow,
                  devices: _visibleDevices(),
                  localDevice: _localDevice,
                  selectedDevice: _selectedDevice,
                  selectedFile: _selectedFile,
                  selectedFiles: _selectedFiles,
                  transferProgress: _transferProgress,
                  transferStatus: _transferStatus,
                  transferError: _transferError,
                  transfers: _transfers,
                  transferFilterIndex: _transferFilterIndex,
                  networkLabel: _networkLabel,
                  searchQuery: _searchQuery,
                  discovering: _discovering,
                  discoverySupported: _discoverySupported,
                  autoReceive: _autoReceive,
                  askBeforeReceive: _askBeforeReceive,
                  trustReceive: _trustReceive,
                  encrypt: _encrypt,
                  saveDirectory: _saveDirectory,
                  trustedIdentities: _trustedIdentities,
                  onTabSelected: _openTab,
                  onSend: _openSend,
                  onSearchChanged: (value) {
                    setState(() => _searchQuery = value);
                  },
                  onRefreshDevices: _refreshDevices,
                  onAddManualDevice: _showAddDeviceDialog,
                  onPickFile: _pickTransferFile,
                  onStartFileTransfer: _startSelectedTransfer,
                  onStartTransfer: _openActiveTransfer,
                  onOpenTransferItem: _openTransferItem,
                  onTransferFilterChanged: (index) {
                    setState(() => _transferFilterIndex = index);
                  },
                  onReceivePreview: _openReceive,
                  onBack: _goBack,
                  onRenameDevice: _showRenameDeviceDialog,
                  onChooseSaveDirectory: _chooseSaveDirectory,
                  onResetSaveDirectory: _resetSaveDirectory,
                  onUntrustDevice: _untrustDevice,
                  onAutoReceiveChanged: _setAutoReceive,
                  onAskBeforeReceiveChanged: _setAskBeforeReceive,
                  onTrustReceiveChanged: _setTrustReceive,
                  onEncryptChanged: _setEncrypt,
                  onClearHistory: _clearFinishedTransfers,
                );
        },
      ),
    );
  }
}

class _RenameDeviceDialog extends StatefulWidget {
  const _RenameDeviceDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameDeviceDialog> createState() => _RenameDeviceDialogState();
}

class _RenameDeviceDialogState extends State<_RenameDeviceDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改设备名称'),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _controller,
          decoration: const InputDecoration(
            labelText: '设备名称',
            hintText: '例如：客厅 MacBook',
          ),
          validator: (value) {
            final name = value?.trim() ?? '';
            if (name.isEmpty) return '请输入设备名称';
            if (name.length > 32) return '设备名称不能超过 32 个字符';
            return null;
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.of(context).pop(_controller.text.trim());
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

// 桌面端外壳：负责把应用居中放在一个固定最大宽度的窗口容器里。
class _DesktopShell extends StatelessWidget {
  const _DesktopShell({
    required this.tab,
    required this.flow,
    required this.devices,
    required this.localDevice,
    required this.selectedDevice,
    required this.selectedFile,
    required this.selectedFiles,
    required this.transferProgress,
    required this.transferStatus,
    required this.transferError,
    required this.transfers,
    required this.transferFilterIndex,
    required this.networkLabel,
    required this.searchQuery,
    required this.discovering,
    required this.discoverySupported,
    required this.autoReceive,
    required this.askBeforeReceive,
    required this.trustReceive,
    required this.encrypt,
    required this.saveDirectory,
    required this.trustedIdentities,
    required this.onTabSelected,
    required this.onSend,
    required this.onSearchChanged,
    required this.onRefreshDevices,
    required this.onAddManualDevice,
    required this.onPickFile,
    required this.onStartFileTransfer,
    required this.onStartTransfer,
    required this.onOpenTransferItem,
    required this.onTransferFilterChanged,
    required this.onReceivePreview,
    required this.onBack,
    required this.onRenameDevice,
    required this.onChooseSaveDirectory,
    required this.onResetSaveDirectory,
    required this.onUntrustDevice,
    required this.onAutoReceiveChanged,
    required this.onAskBeforeReceiveChanged,
    required this.onTrustReceiveChanged,
    required this.onEncryptChanged,
    required this.onClearHistory,
  });

  final AirTab tab;
  final FlowPage flow;
  final List<DeviceItem> devices;
  final DeviceItem localDevice;
  final DeviceItem selectedDevice;
  final SelectedTransferFile? selectedFile;
  final List<SelectedTransferFile> selectedFiles;
  final TransferProgress? transferProgress;
  final String transferStatus;
  final String? transferError;
  final List<TransferItem> transfers;
  final int transferFilterIndex;
  final String networkLabel;
  final String searchQuery;
  final bool discovering;
  final bool discoverySupported;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;
  final String? saveDirectory;
  final List<TrustedDeviceIdentity> trustedIdentities;
  final ValueChanged<AirTab> onTabSelected;
  final ValueChanged<DeviceItem> onSend;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefreshDevices;
  final Future<void> Function(BuildContext) onAddManualDevice;
  final Future<void> Function() onPickFile;
  final Future<void> Function() onStartFileTransfer;
  final VoidCallback onStartTransfer;
  final ValueChanged<TransferItem> onOpenTransferItem;
  final ValueChanged<int> onTransferFilterChanged;
  final VoidCallback onReceivePreview;
  final VoidCallback onBack;
  final Future<void> Function(BuildContext) onRenameDevice;
  final Future<void> Function(BuildContext) onChooseSaveDirectory;
  final VoidCallback onResetSaveDirectory;
  final ValueChanged<TrustedDeviceIdentity> onUntrustDevice;
  final ValueChanged<bool> onAutoReceiveChanged;
  final ValueChanged<bool> onAskBeforeReceiveChanged;
  final ValueChanged<bool> onTrustReceiveChanged;
  final ValueChanged<bool> onEncryptChanged;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFF9FBFF), Color(0xFFF1F6FF)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1180),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: _DesktopWindow(
                  tab: tab,
                  flow: flow,
                  devices: devices,
                  localDevice: localDevice,
                  selectedDevice: selectedDevice,
                  selectedFile: selectedFile,
                  selectedFiles: selectedFiles,
                  transferProgress: transferProgress,
                  transferStatus: transferStatus,
                  transferError: transferError,
                  transfers: transfers,
                  transferFilterIndex: transferFilterIndex,
                  networkLabel: networkLabel,
                  searchQuery: searchQuery,
                  discovering: discovering,
                  discoverySupported: discoverySupported,
                  autoReceive: autoReceive,
                  askBeforeReceive: askBeforeReceive,
                  trustReceive: trustReceive,
                  encrypt: encrypt,
                  saveDirectory: saveDirectory,
                  trustedIdentities: trustedIdentities,
                  onTabSelected: onTabSelected,
                  onSend: onSend,
                  onSearchChanged: onSearchChanged,
                  onRefreshDevices: onRefreshDevices,
                  onAddManualDevice: onAddManualDevice,
                  onPickFile: onPickFile,
                  onStartFileTransfer: onStartFileTransfer,
                  onStartTransfer: onStartTransfer,
                  onOpenTransferItem: onOpenTransferItem,
                  onTransferFilterChanged: onTransferFilterChanged,
                  onReceivePreview: onReceivePreview,
                  onBack: onBack,
                  onRenameDevice: onRenameDevice,
                  onChooseSaveDirectory: onChooseSaveDirectory,
                  onResetSaveDirectory: onResetSaveDirectory,
                  onUntrustDevice: onUntrustDevice,
                  onAutoReceiveChanged: onAutoReceiveChanged,
                  onAskBeforeReceiveChanged: onAskBeforeReceiveChanged,
                  onTrustReceiveChanged: onTrustReceiveChanged,
                  onEncryptChanged: onEncryptChanged,
                  onClearHistory: onClearHistory,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// 桌面端主体窗口：左侧是导航栏，右侧由 _MainContent 按 flow 切换页面。
class _DesktopWindow extends StatelessWidget {
  const _DesktopWindow({
    required this.tab,
    required this.flow,
    required this.devices,
    required this.localDevice,
    required this.selectedDevice,
    required this.selectedFile,
    required this.selectedFiles,
    required this.transferProgress,
    required this.transferStatus,
    required this.transferError,
    required this.transfers,
    required this.transferFilterIndex,
    required this.networkLabel,
    required this.searchQuery,
    required this.discovering,
    required this.discoverySupported,
    required this.autoReceive,
    required this.askBeforeReceive,
    required this.trustReceive,
    required this.encrypt,
    required this.saveDirectory,
    required this.trustedIdentities,
    required this.onTabSelected,
    required this.onSend,
    required this.onSearchChanged,
    required this.onRefreshDevices,
    required this.onAddManualDevice,
    required this.onPickFile,
    required this.onStartFileTransfer,
    required this.onStartTransfer,
    required this.onOpenTransferItem,
    required this.onTransferFilterChanged,
    required this.onReceivePreview,
    required this.onBack,
    required this.onRenameDevice,
    required this.onChooseSaveDirectory,
    required this.onResetSaveDirectory,
    required this.onUntrustDevice,
    required this.onAutoReceiveChanged,
    required this.onAskBeforeReceiveChanged,
    required this.onTrustReceiveChanged,
    required this.onEncryptChanged,
    required this.onClearHistory,
  });

  final AirTab tab;
  final FlowPage flow;
  final List<DeviceItem> devices;
  final DeviceItem localDevice;
  final DeviceItem selectedDevice;
  final SelectedTransferFile? selectedFile;
  final List<SelectedTransferFile> selectedFiles;
  final TransferProgress? transferProgress;
  final String transferStatus;
  final String? transferError;
  final List<TransferItem> transfers;
  final int transferFilterIndex;
  final String networkLabel;
  final String searchQuery;
  final bool discovering;
  final bool discoverySupported;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;
  final String? saveDirectory;
  final List<TrustedDeviceIdentity> trustedIdentities;
  final ValueChanged<AirTab> onTabSelected;
  final ValueChanged<DeviceItem> onSend;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefreshDevices;
  final Future<void> Function(BuildContext) onAddManualDevice;
  final Future<void> Function() onPickFile;
  final Future<void> Function() onStartFileTransfer;
  final VoidCallback onStartTransfer;
  final ValueChanged<TransferItem> onOpenTransferItem;
  final ValueChanged<int> onTransferFilterChanged;
  final VoidCallback onReceivePreview;
  final VoidCallback onBack;
  final Future<void> Function(BuildContext) onRenameDevice;
  final Future<void> Function(BuildContext) onChooseSaveDirectory;
  final VoidCallback onResetSaveDirectory;
  final ValueChanged<TrustedDeviceIdentity> onUntrustDevice;
  final ValueChanged<bool> onAutoReceiveChanged;
  final ValueChanged<bool> onAskBeforeReceiveChanged;
  final ValueChanged<bool> onTrustReceiveChanged;
  final ValueChanged<bool> onEncryptChanged;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: _ink.withValues(alpha: 0.08),
            blurRadius: 36,
            offset: const Offset(0, 18),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Row(
          children: [
            _DesktopSidebar(tab: tab, onTabSelected: onTabSelected),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(30, 26, 30, 28),
                child: _MainContent(
                  isDesktop: true,
                  tab: tab,
                  flow: flow,
                  devices: devices,
                  localDevice: localDevice,
                  selectedDevice: selectedDevice,
                  selectedFile: selectedFile,
                  selectedFiles: selectedFiles,
                  transferProgress: transferProgress,
                  transferStatus: transferStatus,
                  transferError: transferError,
                  transfers: transfers,
                  transferFilterIndex: transferFilterIndex,
                  networkLabel: networkLabel,
                  searchQuery: searchQuery,
                  discovering: discovering,
                  discoverySupported: discoverySupported,
                  autoReceive: autoReceive,
                  askBeforeReceive: askBeforeReceive,
                  trustReceive: trustReceive,
                  encrypt: encrypt,
                  saveDirectory: saveDirectory,
                  trustedIdentities: trustedIdentities,
                  onSend: onSend,
                  onSearchChanged: onSearchChanged,
                  onRefreshDevices: onRefreshDevices,
                  onAddManualDevice: onAddManualDevice,
                  onPickFile: onPickFile,
                  onStartFileTransfer: onStartFileTransfer,
                  onStartTransfer: onStartTransfer,
                  onOpenTransferItem: onOpenTransferItem,
                  onTransferFilterChanged: onTransferFilterChanged,
                  onReceivePreview: onReceivePreview,
                  onBack: onBack,
                  onRenameDevice: onRenameDevice,
                  onChooseSaveDirectory: onChooseSaveDirectory,
                  onResetSaveDirectory: onResetSaveDirectory,
                  onUntrustDevice: onUntrustDevice,
                  onAutoReceiveChanged: onAutoReceiveChanged,
                  onAskBeforeReceiveChanged: onAskBeforeReceiveChanged,
                  onTrustReceiveChanged: onTrustReceiveChanged,
                  onEncryptChanged: onEncryptChanged,
                  onClearHistory: onClearHistory,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 移动端外壳：主体内容占满屏幕，底部使用 Material NavigationBar。
class _MobileShell extends StatelessWidget {
  const _MobileShell({
    required this.tab,
    required this.flow,
    required this.devices,
    required this.localDevice,
    required this.selectedDevice,
    required this.selectedFile,
    required this.selectedFiles,
    required this.transferProgress,
    required this.transferStatus,
    required this.transferError,
    required this.transfers,
    required this.transferFilterIndex,
    required this.networkLabel,
    required this.searchQuery,
    required this.discovering,
    required this.discoverySupported,
    required this.autoReceive,
    required this.askBeforeReceive,
    required this.trustReceive,
    required this.encrypt,
    required this.saveDirectory,
    required this.trustedIdentities,
    required this.onTabSelected,
    required this.onSend,
    required this.onSearchChanged,
    required this.onRefreshDevices,
    required this.onAddManualDevice,
    required this.onPickFile,
    required this.onStartFileTransfer,
    required this.onStartTransfer,
    required this.onOpenTransferItem,
    required this.onTransferFilterChanged,
    required this.onReceivePreview,
    required this.onBack,
    required this.onRenameDevice,
    required this.onChooseSaveDirectory,
    required this.onResetSaveDirectory,
    required this.onUntrustDevice,
    required this.onAutoReceiveChanged,
    required this.onAskBeforeReceiveChanged,
    required this.onTrustReceiveChanged,
    required this.onEncryptChanged,
    required this.onClearHistory,
  });

  final AirTab tab;
  final FlowPage flow;
  final List<DeviceItem> devices;
  final DeviceItem localDevice;
  final DeviceItem selectedDevice;
  final SelectedTransferFile? selectedFile;
  final List<SelectedTransferFile> selectedFiles;
  final TransferProgress? transferProgress;
  final String transferStatus;
  final String? transferError;
  final List<TransferItem> transfers;
  final int transferFilterIndex;
  final String networkLabel;
  final String searchQuery;
  final bool discovering;
  final bool discoverySupported;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;
  final String? saveDirectory;
  final List<TrustedDeviceIdentity> trustedIdentities;
  final ValueChanged<AirTab> onTabSelected;
  final ValueChanged<DeviceItem> onSend;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefreshDevices;
  final Future<void> Function(BuildContext) onAddManualDevice;
  final Future<void> Function() onPickFile;
  final Future<void> Function() onStartFileTransfer;
  final VoidCallback onStartTransfer;
  final ValueChanged<TransferItem> onOpenTransferItem;
  final ValueChanged<int> onTransferFilterChanged;
  final VoidCallback onReceivePreview;
  final VoidCallback onBack;
  final Future<void> Function(BuildContext) onRenameDevice;
  final Future<void> Function(BuildContext) onChooseSaveDirectory;
  final VoidCallback onResetSaveDirectory;
  final ValueChanged<TrustedDeviceIdentity> onUntrustDevice;
  final ValueChanged<bool> onAutoReceiveChanged;
  final ValueChanged<bool> onAskBeforeReceiveChanged;
  final ValueChanged<bool> onTrustReceiveChanged;
  final ValueChanged<bool> onEncryptChanged;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    final showTabs = flow == FlowPage.main;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFBFDFF), Color(0xFFF2F7FF)],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            child: _MainContent(
              isDesktop: false,
              tab: tab,
              flow: flow,
              devices: devices,
              localDevice: localDevice,
              selectedDevice: selectedDevice,
              selectedFile: selectedFile,
              selectedFiles: selectedFiles,
              transferProgress: transferProgress,
              transferStatus: transferStatus,
              transferError: transferError,
              transfers: transfers,
              transferFilterIndex: transferFilterIndex,
              networkLabel: networkLabel,
              searchQuery: searchQuery,
              discovering: discovering,
              discoverySupported: discoverySupported,
              autoReceive: autoReceive,
              askBeforeReceive: askBeforeReceive,
              trustReceive: trustReceive,
              encrypt: encrypt,
              saveDirectory: saveDirectory,
              trustedIdentities: trustedIdentities,
              onSend: onSend,
              onSearchChanged: onSearchChanged,
              onRefreshDevices: onRefreshDevices,
              onAddManualDevice: onAddManualDevice,
              onPickFile: onPickFile,
              onStartFileTransfer: onStartFileTransfer,
              onStartTransfer: onStartTransfer,
              onOpenTransferItem: onOpenTransferItem,
              onTransferFilterChanged: onTransferFilterChanged,
              onReceivePreview: onReceivePreview,
              onBack: onBack,
              onRenameDevice: onRenameDevice,
              onChooseSaveDirectory: onChooseSaveDirectory,
              onResetSaveDirectory: onResetSaveDirectory,
              onUntrustDevice: onUntrustDevice,
              onAutoReceiveChanged: onAutoReceiveChanged,
              onAskBeforeReceiveChanged: onAskBeforeReceiveChanged,
              onTrustReceiveChanged: onTrustReceiveChanged,
              onEncryptChanged: onEncryptChanged,
              onClearHistory: onClearHistory,
            ),
          ),
        ),
      ),
      bottomNavigationBar: showTabs
          ? _MobileTabs(tab: tab, onTabSelected: onTabSelected)
          : null,
    );
  }
}

// 页面分发器：根据当前 tab 和 flow 选择要展示的具体页面组件。
class _MainContent extends StatelessWidget {
  const _MainContent({
    required this.isDesktop,
    required this.tab,
    required this.flow,
    required this.devices,
    required this.localDevice,
    required this.selectedDevice,
    required this.selectedFile,
    required this.selectedFiles,
    required this.transferProgress,
    required this.transferStatus,
    required this.transferError,
    required this.transfers,
    required this.transferFilterIndex,
    required this.networkLabel,
    required this.searchQuery,
    required this.discovering,
    required this.discoverySupported,
    required this.autoReceive,
    required this.askBeforeReceive,
    required this.trustReceive,
    required this.encrypt,
    required this.saveDirectory,
    required this.trustedIdentities,
    required this.onSend,
    required this.onSearchChanged,
    required this.onRefreshDevices,
    required this.onAddManualDevice,
    required this.onPickFile,
    required this.onStartFileTransfer,
    required this.onStartTransfer,
    required this.onOpenTransferItem,
    required this.onTransferFilterChanged,
    required this.onReceivePreview,
    required this.onBack,
    required this.onRenameDevice,
    required this.onChooseSaveDirectory,
    required this.onResetSaveDirectory,
    required this.onUntrustDevice,
    required this.onAutoReceiveChanged,
    required this.onAskBeforeReceiveChanged,
    required this.onTrustReceiveChanged,
    required this.onEncryptChanged,
    required this.onClearHistory,
  });

  final bool isDesktop;
  final AirTab tab;
  final FlowPage flow;
  final List<DeviceItem> devices;
  final DeviceItem localDevice;
  final DeviceItem selectedDevice;
  final SelectedTransferFile? selectedFile;
  final List<SelectedTransferFile> selectedFiles;
  final TransferProgress? transferProgress;
  final String transferStatus;
  final String? transferError;
  final List<TransferItem> transfers;
  final int transferFilterIndex;
  final String networkLabel;
  final String searchQuery;
  final bool discovering;
  final bool discoverySupported;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;
  final String? saveDirectory;
  final List<TrustedDeviceIdentity> trustedIdentities;
  final ValueChanged<DeviceItem> onSend;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefreshDevices;
  final Future<void> Function(BuildContext) onAddManualDevice;
  final Future<void> Function() onPickFile;
  final Future<void> Function() onStartFileTransfer;
  final VoidCallback onStartTransfer;
  final ValueChanged<TransferItem> onOpenTransferItem;
  final ValueChanged<int> onTransferFilterChanged;
  final VoidCallback onReceivePreview;
  final VoidCallback onBack;
  final Future<void> Function(BuildContext) onRenameDevice;
  final Future<void> Function(BuildContext) onChooseSaveDirectory;
  final VoidCallback onResetSaveDirectory;
  final ValueChanged<TrustedDeviceIdentity> onUntrustDevice;
  final ValueChanged<bool> onAutoReceiveChanged;
  final ValueChanged<bool> onAskBeforeReceiveChanged;
  final ValueChanged<bool> onTrustReceiveChanged;
  final ValueChanged<bool> onEncryptChanged;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    if (flow == FlowPage.send) {
      return _SendPage(
        isDesktop: isDesktop,
        device: selectedDevice,
        selectedFiles: selectedFiles,
        onBack: onBack,
        onPickFile: onPickFile,
        onStartTransfer: onStartFileTransfer,
      );
    }
    if (flow == FlowPage.activeTransfer) {
      return _ActiveTransferPage(
        isDesktop: isDesktop,
        file: selectedFile,
        progress: transferProgress,
        status: transferStatus,
        error: transferError,
        onBack: onBack,
      );
    }
    if (flow == FlowPage.receive) {
      return _ReceivePage(isDesktop: isDesktop, onBack: onBack);
    }

    return switch (tab) {
      AirTab.devices => _DevicesPage(
        isDesktop: isDesktop,
        devices: devices,
        localDevice: localDevice,
        networkLabel: networkLabel,
        searchQuery: searchQuery,
        discovering: discovering,
        discoverySupported: discoverySupported,
        onSend: onSend,
        onSearchChanged: onSearchChanged,
        onRefreshDevices: onRefreshDevices,
        onAddManualDevice: onAddManualDevice,
        onReceivePreview: onReceivePreview,
      ),
      AirTab.transfers => _TransfersPage(
        isDesktop: isDesktop,
        transfers: transfers,
        selectedIndex: transferFilterIndex,
        onChanged: onTransferFilterChanged,
        onOpenTransfer: onOpenTransferItem,
      ),
      AirTab.history => _HistoryPage(
        isDesktop: isDesktop,
        transfers: transfers,
      ),
      AirTab.settings => _SettingsPage(
        isDesktop: isDesktop,
        localDevice: localDevice,
        networkLabel: networkLabel,
        autoReceive: autoReceive,
        askBeforeReceive: askBeforeReceive,
        trustReceive: trustReceive,
        encrypt: encrypt,
        saveDirectory: saveDirectory,
        trustedIdentities: trustedIdentities,
        hasHistory: transfers.any(
          (item) => item.status != TransferItemStatus.running,
        ),
        onAutoReceiveChanged: onAutoReceiveChanged,
        onAskBeforeReceiveChanged: onAskBeforeReceiveChanged,
        onTrustReceiveChanged: onTrustReceiveChanged,
        onEncryptChanged: onEncryptChanged,
        onRenameDevice: onRenameDevice,
        onChooseSaveDirectory: onChooseSaveDirectory,
        onResetSaveDirectory: onResetSaveDirectory,
        onUntrustDevice: onUntrustDevice,
        onClearHistory: onClearHistory,
      ),
    };
  }
}

// 桌面端侧边栏和移动端底部导航都使用同一组 AirTab，避免两端页面不同步。
class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({required this.tab, required this.onTabSelected});

  final AirTab tab;
  final ValueChanged<AirTab> onTabSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AirLinkLocalizations.of(context);
    return Container(
      width: 174,
      color: const Color(0xFFF8FAFD),
      padding: const EdgeInsets.fromLTRB(18, 24, 14, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _AppIcon(size: 42),
              const SizedBox(width: 10),
              Text('AirLink', style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
          const SizedBox(height: 30),
          _SideItem(
            tab: AirTab.devices,
            current: tab,
            icon: Icons.devices_rounded,
            label: l10n.devicesTab,
            onTap: onTabSelected,
          ),
          _SideItem(
            tab: AirTab.transfers,
            current: tab,
            icon: Icons.swap_vert_rounded,
            label: l10n.transfersTab,
            onTap: onTabSelected,
          ),
          _SideItem(
            tab: AirTab.history,
            current: tab,
            icon: Icons.history_rounded,
            label: l10n.historyTab,
            onTap: onTabSelected,
          ),
          _SideItem(
            tab: AirTab.settings,
            current: tab,
            icon: Icons.settings_outlined,
            label: l10n.settingsTab,
            onTap: onTabSelected,
          ),
          const Spacer(),
          const _StorageUsage(),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () {},
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(40),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                ),
              ),
              child: const Text('升级专业版'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    required this.tab,
    required this.current,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final AirTab tab;
  final AirTab current;
  final IconData icon;
  final String label;
  final ValueChanged<AirTab> onTap;

  @override
  Widget build(BuildContext context) {
    final selected = tab == current;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () => onTap(tab),
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFFEAF2FF) : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Icon(icon, color: selected ? _blue : _muted, size: 20),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  color: selected ? _blue : _ink,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileTabs extends StatelessWidget {
  const _MobileTabs({required this.tab, required this.onTabSelected});

  final AirTab tab;
  final ValueChanged<AirTab> onTabSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AirLinkLocalizations.of(context);
    return NavigationBar(
      selectedIndex: tab.index,
      height: 72,
      backgroundColor: Colors.white,
      indicatorColor: const Color(0xFFEAF2FF),
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      onDestinationSelected: (index) => onTabSelected(AirTab.values[index]),
      destinations: [
        NavigationDestination(
          icon: const Icon(Icons.devices_rounded),
          selectedIcon: const Icon(Icons.devices_rounded, color: _blue),
          label: l10n.devicesTab,
        ),
        NavigationDestination(
          icon: const Icon(Icons.swap_vert_rounded),
          selectedIcon: const Icon(Icons.swap_vert_rounded, color: _blue),
          label: l10n.transfersTab,
        ),
        NavigationDestination(
          icon: const Icon(Icons.history_rounded),
          selectedIcon: const Icon(Icons.history_rounded, color: _blue),
          label: l10n.historyTab,
        ),
        NavigationDestination(
          icon: const Icon(Icons.settings_outlined),
          selectedIcon: const Icon(Icons.settings, color: _blue),
          label: l10n.settingsTab,
        ),
      ],
    );
  }
}

// 设备页：展示本机、附近设备、搜索框、刷新和手动添加入口。
class _DevicesPage extends StatelessWidget {
  const _DevicesPage({
    required this.isDesktop,
    required this.devices,
    required this.localDevice,
    required this.networkLabel,
    required this.searchQuery,
    required this.discovering,
    required this.discoverySupported,
    required this.onSend,
    required this.onSearchChanged,
    required this.onRefreshDevices,
    required this.onAddManualDevice,
    required this.onReceivePreview,
  });

  final bool isDesktop;
  final List<DeviceItem> devices;
  final DeviceItem localDevice;
  final String networkLabel;
  final String searchQuery;
  final bool discovering;
  final bool discoverySupported;
  final ValueChanged<DeviceItem> onSend;
  final ValueChanged<String> onSearchChanged;
  final Future<void> Function() onRefreshDevices;
  final Future<void> Function(BuildContext) onAddManualDevice;
  final VoidCallback onReceivePreview;

  @override
  Widget build(BuildContext context) {
    final nearbyDevices = devices.where((device) => !device.local).toList();
    if (isDesktop) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _DesktopToolbar(
            title: '附近设备',
            subtitle: discoverySupported
                ? '当前网络：WiFi ($networkLabel)'
                : '当前环境不支持 UDP 设备发现，可手动添加设备',
            searchQuery: searchQuery,
            onSearchChanged: onSearchChanged,
            onRefresh: onRefreshDevices,
            discovering: discovering,
            trailing: FilledButton.icon(
              onPressed: () => onAddManualDevice(context),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加设备'),
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
          ),
          const SizedBox(height: 22),
          Expanded(
            child: devices.length <= 1
                ? _EmptyDevicesState(
                    discoverySupported: discoverySupported,
                    discovering: discovering,
                    onAddManualDevice: () => onAddManualDevice(context),
                  )
                : ListView.separated(
                    itemBuilder: (context, index) {
                      final device = devices[index];
                      return _DeviceCard(
                        device: device,
                        isDesktop: true,
                        onSend: () => onSend(device),
                      );
                    },
                    separatorBuilder: (_, _) => const SizedBox(height: 14),
                    itemCount: devices.length,
                  ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _MobileHeader(
          title: 'AirLink',
          actions: [
            IconButton(
              onPressed: onRefreshDevices,
              icon: discovering
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
            IconButton(
              onPressed: () => onAddManualDevice(context),
              icon: const Icon(Icons.add_circle_outline_rounded),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _MobileSearchBox(query: searchQuery, onChanged: onSearchChanged),
        const SizedBox(height: 18),
        const Text(
          '我的设备',
          style: TextStyle(
            color: _ink,
            fontWeight: FontWeight.w800,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 10),
        _MyDeviceBanner(device: localDevice, onTap: onReceivePreview),
        const SizedBox(height: 24),
        const Text(
          '附近设备',
          style: TextStyle(
            color: _ink,
            fontWeight: FontWeight.w800,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: nearbyDevices.isEmpty
              ? _EmptyDevicesState(
                  discoverySupported: discoverySupported,
                  discovering: discovering,
                  onAddManualDevice: () => onAddManualDevice(context),
                )
              : ListView.separated(
                  itemBuilder: (context, index) {
                    final device = nearbyDevices[index];
                    return _DeviceCard(
                      device: device,
                      isDesktop: false,
                      onSend: () => onSend(device),
                    );
                  },
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemCount: nearbyDevices.length,
                ),
        ),
      ],
    );
  }
}

class _DesktopToolbar extends StatelessWidget {
  const _DesktopToolbar({
    required this.title,
    required this.subtitle,
    this.searchQuery = '',
    this.onSearchChanged,
    this.onRefresh,
    this.discovering = false,
    this.trailing,
  });

  final String title;
  final String subtitle;
  final String searchQuery;
  final ValueChanged<String>? onSearchChanged;
  final Future<void> Function()? onRefresh;
  final bool discovering;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 7),
              Text(
                subtitle,
                style: const TextStyle(color: _muted, fontSize: 13),
              ),
            ],
          ),
        ),
        const SizedBox(width: 18),
        _SearchBox(query: searchQuery, onChanged: onSearchChanged ?? (_) {}),
        const SizedBox(width: 12),
        _IconAction(
          icon: discovering ? Icons.sync_rounded : Icons.refresh_rounded,
          onPressed: onRefresh ?? () async {},
        ),
        const SizedBox(width: 12),
        ?trailing,
      ],
    );
  }
}

class _EmptyDevicesState extends StatelessWidget {
  const _EmptyDevicesState({
    required this.discoverySupported,
    required this.discovering,
    required this.onAddManualDevice,
  });

  final bool discoverySupported;
  final bool discovering;
  final VoidCallback onAddManualDevice;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 70,
              height: 70,
              decoration: BoxDecoration(
                color: const Color(0xFFEAF2FF),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                discovering ? Icons.radar_rounded : Icons.wifi_tethering_off,
                color: _blue,
                size: 34,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              discovering ? '正在发现附近设备' : '暂无附近设备',
              style: const TextStyle(
                color: _ink,
                fontWeight: FontWeight.w900,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              discoverySupported
                  ? '请确认另一台设备也打开 AirLink，并连接到同一个 Wi-Fi。'
                  : '当前平台不支持局域网广播发现，可以先手动添加 IP。',
              textAlign: TextAlign.center,
              style: const TextStyle(color: _muted, height: 1.5),
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: onAddManualDevice,
              icon: const Icon(Icons.add_rounded),
              label: const Text('手动添加设备'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _blue,
                side: const BorderSide(color: Color(0xFFCFE0FF)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchBox extends StatefulWidget {
  const _SearchBox({required this.query, required this.onChanged});

  final String query;
  final ValueChanged<String> onChanged;

  @override
  State<_SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<_SearchBox> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.query);
  }

  @override
  void didUpdateWidget(covariant _SearchBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != _controller.text) {
      _controller.text = widget.query;
      _controller.selection = TextSelection.collapsed(
        offset: _controller.text.length,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 300,
      height: 38,
      decoration: BoxDecoration(
        color: const Color(0xFFF4F6FA),
        borderRadius: BorderRadius.circular(20),
      ),
      child: TextField(
        controller: _controller,
        onChanged: widget.onChanged,
        textInputAction: TextInputAction.search,
        style: const TextStyle(color: _ink, fontSize: 13),
        decoration: const InputDecoration(
          isDense: true,
          hintText: '搜索设备',
          hintStyle: TextStyle(color: _muted, fontSize: 13),
          prefixIcon: Icon(Icons.search_rounded, color: _muted, size: 18),
          prefixIconConstraints: BoxConstraints(minWidth: 38),
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        ),
      ),
    );
  }
}

class _MobileSearchBox extends StatelessWidget {
  const _MobileSearchBox({required this.query, required this.onChanged});

  final String query;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: '搜索设备或 IP',
        prefixIcon: const Icon(Icons.search_rounded),
        filled: true,
        fillColor: const Color(0xFFF4F6FA),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.device,
    required this.isDesktop,
    required this.onSend,
  });

  final DeviceItem device;
  final bool isDesktop;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return _Card(
      padding: EdgeInsets.all(isDesktop ? 18 : 12),
      child: Row(
        children: [
          _DeviceIcon(device: device, size: isDesktop ? 54 : 42),
          SizedBox(width: isDesktop ? 18 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        device.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _ink,
                          fontWeight: FontWeight.w800,
                          fontSize: isDesktop ? 16 : 14,
                        ),
                      ),
                    ),
                    if (device.local) ...[
                      const SizedBox(width: 8),
                      const _StatusPill(label: '本机', color: _blue),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  '${device.platform} · ${device.ip}',
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (!device.local)
            isDesktop
                ? Row(
                    children: [
                      const Icon(
                        Icons.file_download_outlined,
                        color: _green,
                        size: 18,
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: onSend,
                        icon: const Icon(Icons.upload_file_rounded, size: 17),
                        label: const Text('发送文件'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _blue,
                          side: const BorderSide(color: Color(0xFFCFE0FF)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ],
                  )
                : IconButton(
                    onPressed: onSend,
                    icon: const Icon(Icons.file_upload_outlined),
                    color: _blue,
                  ),
        ],
      ),
    );
  }
}

class _TransfersPage extends StatelessWidget {
  const _TransfersPage({
    required this.isDesktop,
    required this.transfers,
    required this.selectedIndex,
    required this.onChanged,
    required this.onOpenTransfer,
  });

  final bool isDesktop;
  final List<TransferItem> transfers;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final ValueChanged<TransferItem> onOpenTransfer;

  @override
  Widget build(BuildContext context) {
    final visibleTransfers = _filteredTransfers(transfers, selectedIndex);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isDesktop)
          _DesktopToolbar(title: '传输', subtitle: '正在进行的任务与最近完成项')
        else
          _MobileHeader(
            title: '传输中',
            actions: [
              IconButton(onPressed: () {}, icon: const Icon(Icons.more_horiz)),
            ],
          ),
        const SizedBox(height: 18),
        _SegmentedTabs(
          labels: const ['全部', '进行中', '已完成', '已失败'],
          selectedIndex: selectedIndex,
          compact: !isDesktop,
          onChanged: onChanged,
        ),
        const SizedBox(height: 18),
        Expanded(
          child: visibleTransfers.isEmpty
              ? _TransferEmptyState(
                  isDesktop: isDesktop,
                  filterLabel: _transferFilterLabel(selectedIndex),
                )
              : ListView.separated(
                  itemBuilder: (context, index) {
                    final task = visibleTransfers[index];
                    return _TransferRow(
                      transfer: task,
                      isDesktop: isDesktop,
                      onTap: task.active ? () => onOpenTransfer(task) : null,
                    );
                  },
                  separatorBuilder: (_, _) =>
                      const Divider(height: 22, color: _line),
                  itemCount: visibleTransfers.length,
                ),
        ),
      ],
    );
  }
}

class _TransferEmptyState extends StatelessWidget {
  const _TransferEmptyState({
    required this.isDesktop,
    required this.filterLabel,
  });

  final bool isDesktop;
  final String filterLabel;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: isDesktop ? 32 : 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: isDesktop ? 62 : 56,
              height: isDesktop ? 62 : 56,
              decoration: BoxDecoration(
                color: const Color(0xFFEAF2FF),
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(Icons.swap_vert_rounded, color: _blue),
            ),
            const SizedBox(height: 16),
            Text(
              filterLabel == '全部' ? '暂无传输任务' : '暂无$filterLabel任务',
              style: const TextStyle(
                color: _ink,
                fontWeight: FontWeight.w900,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '从设备页选择目标设备并发送文件后，任务会出现在这里。',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({
    required this.transfer,
    required this.isDesktop,
    this.onTap,
  });

  final TransferItem transfer;
  final bool isDesktop;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: isDesktop ? 8 : 6,
          horizontal: isDesktop ? 6 : 0,
        ),
        child: Row(
          children: [
            _FileIcon(file: transfer.file, size: isDesktop ? 42 : 38),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          transfer.file,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            color: _ink,
                          ),
                        ),
                      ),
                      Text(
                        transfer.trailing,
                        style: TextStyle(
                          color: transfer.statusColor,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    transfer.meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                  if (transfer.active) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: transfer.progress,
                        minHeight: 6,
                        backgroundColor: const Color(0xFFE8EEF8),
                        valueColor: const AlwaysStoppedAnimation(_blue),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      transfer.detail,
                      style: const TextStyle(color: _muted, fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(transfer.statusIcon, color: transfer.statusColor, size: 22),
          ],
        ),
      ),
    );
  }
}

class _HistoryPage extends StatefulWidget {
  const _HistoryPage({required this.isDesktop, required this.transfers});

  final bool isDesktop;
  final List<TransferItem> transfers;

  @override
  State<_HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<_HistoryPage> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final visibleHistory = _filteredHistory(widget.transfers, _selectedIndex);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.isDesktop)
          Row(
            children: [
              Expanded(
                child: Text(
                  '历史记录',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              _SegmentedTabs(
                labels: const ['全部', '发送', '接收'],
                selectedIndex: _selectedIndex,
                compact: false,
                onChanged: (index) => setState(() => _selectedIndex = index),
              ),
            ],
          )
        else
          _MobileHeader(title: '历史记录'),
        const SizedBox(height: 18),
        if (!widget.isDesktop)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: _SegmentedTabs(
              labels: const ['全部', '发送', '接收'],
              selectedIndex: _selectedIndex,
              compact: true,
              onChanged: (index) => setState(() => _selectedIndex = index),
            ),
          ),
        Expanded(
          child: _Card(
            padding: EdgeInsets.symmetric(
              vertical: widget.isDesktop ? 14 : 4,
              horizontal: widget.isDesktop ? 18 : 4,
            ),
            child: visibleHistory.isEmpty
                ? _HistoryEmptyState(
                    filterLabel: _historyFilterLabel(_selectedIndex),
                  )
                : ListView.separated(
                    itemBuilder: (context, index) {
                      final item = visibleHistory[index];
                      return _HistoryRow(
                        item: item,
                        isDesktop: widget.isDesktop,
                      );
                    },
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, color: _line),
                    itemCount: visibleHistory.length,
                  ),
          ),
        ),
      ],
    );
  }
}

class _HistoryEmptyState extends StatelessWidget {
  const _HistoryEmptyState({required this.filterLabel});

  final String filterLabel;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: const Color(0xFFEAF2FF),
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(Icons.history_rounded, color: _blue),
            ),
            const SizedBox(height: 16),
            Text(
              filterLabel == '全部' ? '暂无历史记录' : '暂无$filterLabel记录',
              style: const TextStyle(
                color: _ink,
                fontWeight: FontWeight.w900,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '完成或失败的传输会自动保存在这里。',
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.item, required this.isDesktop});

  final TransferItem item;
  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: isDesktop ? 14 : 12,
        horizontal: isDesktop ? 0 : 10,
      ),
      child: Row(
        children: [
          _FileIcon(file: item.file, size: 38),
          const SizedBox(width: 12),
          Expanded(
            flex: isDesktop ? 4 : 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.file,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item.meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (isDesktop) ...[
            Expanded(
              child: Text(
                formatBytes(item.totalBytes),
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            ),
            Expanded(
              child: Text(
                _historyTimeLabel(item.updatedAt),
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            ),
          ],
          Text(
            _historyStatusLabel(item.status),
            style: TextStyle(
              color: item.statusColor,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsPage extends StatelessWidget {
  const _SettingsPage({
    required this.isDesktop,
    required this.localDevice,
    required this.networkLabel,
    required this.autoReceive,
    required this.askBeforeReceive,
    required this.trustReceive,
    required this.encrypt,
    required this.saveDirectory,
    required this.trustedIdentities,
    required this.hasHistory,
    required this.onAutoReceiveChanged,
    required this.onAskBeforeReceiveChanged,
    required this.onTrustReceiveChanged,
    required this.onEncryptChanged,
    required this.onRenameDevice,
    required this.onChooseSaveDirectory,
    required this.onResetSaveDirectory,
    required this.onUntrustDevice,
    required this.onClearHistory,
  });

  final bool isDesktop;
  final DeviceItem localDevice;
  final String networkLabel;
  final bool autoReceive;
  final bool askBeforeReceive;
  final bool trustReceive;
  final bool encrypt;
  final String? saveDirectory;
  final List<TrustedDeviceIdentity> trustedIdentities;
  final bool hasHistory;
  final ValueChanged<bool> onAutoReceiveChanged;
  final ValueChanged<bool> onAskBeforeReceiveChanged;
  final ValueChanged<bool> onTrustReceiveChanged;
  final ValueChanged<bool> onEncryptChanged;
  final Future<void> Function(BuildContext) onRenameDevice;
  final Future<void> Function(BuildContext) onChooseSaveDirectory;
  final VoidCallback onResetSaveDirectory;
  final ValueChanged<TrustedDeviceIdentity> onUntrustDevice;
  final VoidCallback onClearHistory;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isDesktop)
          Row(
            children: [
              Expanded(
                child: Text(
                  '设置',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const _WindowDots(),
            ],
          )
        else
          _MobileHeader(title: '设置'),
        const SizedBox(height: 20),
        Expanded(
          child: ListView(
            padding: EdgeInsets.only(bottom: isDesktop ? 8 : 24),
            children: [
              _SettingsSection(
                title: '我的设备',
                children: [
                  _SettingTextRow(
                    icon: Icons.drive_file_rename_outline_rounded,
                    label: '设备名称',
                    value: localDevice.name,
                    actionLabel: '修改',
                    onAction: () => onRenameDevice(context),
                  ),
                  if (localDevice.identityFingerprint != null)
                    _SettingTextRow(
                      icon: Icons.fingerprint_rounded,
                      label: '身份指纹',
                      value: localDevice.identityFingerprint!,
                    ),
                  _SettingTextRow(
                    icon: Icons.router_outlined,
                    label: '本机 IP',
                    value: localDevice.ip,
                  ),
                  _SettingTextRow(
                    icon: Icons.wifi_rounded,
                    label: '当前网络',
                    value: networkLabel,
                  ),
                  _SettingTextRow(
                    icon: Icons.folder_outlined,
                    label: '保存路径',
                    value: _savePathLabel(
                      isDesktop: isDesktop,
                      saveDirectory: saveDirectory,
                    ),
                    actionLabel: saveDirectory == null ? '修改' : '恢复默认',
                    onAction: saveDirectory == null
                        ? () => onChooseSaveDirectory(context)
                        : onResetSaveDirectory,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SettingsSection(
                title: '接收',
                children: [
                  _SettingSwitchRow(
                    icon: Icons.move_to_inbox_rounded,
                    label: '允许接收文件',
                    value: autoReceive,
                    onChanged: onAutoReceiveChanged,
                  ),
                  _SettingSwitchRow(
                    icon: Icons.rule_folder_outlined,
                    label: '接收文件时询问我',
                    subtitle: autoReceive ? null : '开启接收后可配置确认方式',
                    value: askBeforeReceive,
                    onChanged: autoReceive ? onAskBeforeReceiveChanged : null,
                  ),
                  _SettingSwitchRow(
                    icon: Icons.verified_user_outlined,
                    label: '信任设备自动接收',
                    subtitle: autoReceive ? null : '开启接收后可配置可信设备',
                    value: trustReceive,
                    onChanged: autoReceive ? onTrustReceiveChanged : null,
                  ),
                  _SettingTextRow(
                    icon: Icons.info_outline_rounded,
                    label: '接收策略',
                    value: _receivePolicyLabel(
                      autoReceive: autoReceive,
                      askBeforeReceive: askBeforeReceive,
                      trustReceive: trustReceive,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SettingsSection(
                title: '可信设备',
                children: [
                  _SettingTextRow(
                    icon: Icons.devices_other_rounded,
                    label: '已信任设备',
                    value: '${trustedIdentities.length} 台',
                  ),
                  if (trustedIdentities.isEmpty)
                    const _SettingTextRow(
                      icon: Icons.hourglass_empty_rounded,
                      label: '设备列表',
                      value: '暂无可信设备',
                    )
                  else
                    for (final device in trustedIdentities)
                      _SettingTextRow(
                        icon: Icons.verified_rounded,
                        label: device.deviceName,
                        value: _trustedDeviceMeta(device),
                        actionLabel: '移除',
                        onAction: () => onUntrustDevice(device),
                      ),
                ],
              ),
              const SizedBox(height: 14),
              _SettingsSection(
                title: '安全',
                children: [
                  _SettingSwitchRow(
                    icon: Icons.key_rounded,
                    label: '使用授权令牌',
                    subtitle: '上传前必须完成接收授权',
                    value: true,
                    onChanged: null,
                  ),
                  _SettingSwitchRow(
                    icon: Icons.lock_outline_rounded,
                    label: '端到端加密',
                    value: encrypt,
                    onChanged: onEncryptChanged,
                  ),
                  _SettingTextRow(
                    icon: encrypt
                        ? Icons.shield_rounded
                        : Icons.shield_outlined,
                    label: '加密状态',
                    value: encrypt
                        ? '已启用，文件内容使用 AES-GCM 分块加密'
                        : '未启用，当前使用授权令牌保护上传',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SettingsSection(
                title: '历史记录',
                children: [
                  const _SettingTextRow(
                    icon: Icons.history_rounded,
                    label: '保存历史',
                    value: '已持久保存',
                  ),
                  _SettingTextRow(
                    icon: Icons.delete_sweep_outlined,
                    label: '清理历史记录',
                    value: hasHistory ? '可清理' : '暂无记录',
                    actionLabel: '清理',
                    onAction: hasHistory ? onClearHistory : null,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const _SettingsSection(
                title: '关于',
                children: [
                  _SettingTextRow(
                    icon: Icons.info_outline_rounded,
                    label: '版本号',
                    value: '1.0.0',
                  ),
                  _SettingTextRow(
                    icon: Icons.settings_ethernet_rounded,
                    label: '协议端口',
                    value: 'UDP 53317 / HTTP 53318',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SendPage extends StatelessWidget {
  const _SendPage({
    required this.isDesktop,
    required this.device,
    required this.selectedFiles,
    required this.onBack,
    required this.onPickFile,
    required this.onStartTransfer,
  });

  final bool isDesktop;
  final DeviceItem device;
  final List<SelectedTransferFile> selectedFiles;
  final VoidCallback onBack;
  final Future<void> Function() onPickFile;
  final Future<void> Function() onStartTransfer;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _BackTitle(title: '发送文件', isDesktop: isDesktop, onBack: onBack),
        const SizedBox(height: 24),
        const _SectionLabel('选择文件'),
        const SizedBox(height: 10),
        _FileChoiceCard(files: selectedFiles, onPickFile: onPickFile),
        const SizedBox(height: 24),
        const _SectionLabel('选择目标'),
        const SizedBox(height: 10),
        _TargetDeviceCard(device: device),
        const SizedBox(height: 26),
        const _SectionLabel('传输设置'),
        const SizedBox(height: 10),
        const _ActionRow(label: '传输模式', value: '快速传输'),
        const _ActionRow(label: '队列策略', value: '按顺序逐个上传'),
        const Spacer(),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: selectedFiles.isEmpty ? null : onStartTransfer,
            style: FilledButton.styleFrom(
              backgroundColor: _blue,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: const Text(
              '开始发送',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ),
        SizedBox(height: isDesktop ? 0 : 16),
      ],
    );

    if (isDesktop) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: _Card(padding: const EdgeInsets.all(26), child: content),
        ),
      );
    }
    return content;
  }
}

class _ActiveTransferPage extends StatelessWidget {
  const _ActiveTransferPage({
    required this.isDesktop,
    required this.file,
    required this.progress,
    required this.status,
    required this.error,
    required this.onBack,
  });

  final bool isDesktop;
  final SelectedTransferFile? file;
  final TransferProgress? progress;
  final String status;
  final String? error;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final currentProgress = progress;
    final fraction = currentProgress?.fraction ?? 0;
    final percent = currentProgress?.percent ?? 0;
    final isFailed = status == 'failed';
    final isSuccess = status == 'success';
    final title = isFailed
        ? '传输失败'
        : isSuccess
        ? '传输完成'
        : '传输中';
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _BackTitle(title: title, isDesktop: isDesktop, onBack: onBack),
        ),
        const Spacer(),
        SizedBox(
          width: isDesktop ? 180 : 156,
          height: isDesktop ? 180 : 156,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                  value: isFailed ? 1 : fraction,
                  strokeWidth: 12,
                  strokeCap: StrokeCap.round,
                  backgroundColor: const Color(0xFFE9EEF8),
                  valueColor: AlwaysStoppedAnimation(
                    isFailed
                        ? _red
                        : isSuccess
                        ? _green
                        : _blue,
                  ),
                ),
              ),
              Text(
                isFailed
                    ? '失败'
                    : isSuccess
                    ? '完成'
                    : '$percent%',
                style: TextStyle(
                  color: _ink,
                  fontSize: isFailed || isSuccess ? 24 : 30,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Text(
          file?.name ?? '等待文件',
          style: TextStyle(color: _ink, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Text(
          currentProgress == null
              ? (file?.displaySize ?? '-')
              : '${currentProgress.sentLabel} / ${currentProgress.totalLabel}',
          style: const TextStyle(color: _muted),
        ),
        const SizedBox(height: 34),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _Metric(value: currentProgress?.speedLabel ?? '-', label: '速度'),
            _Metric(value: _remainingTime(currentProgress), label: '剩余时间'),
          ],
        ),
        if (error != null) ...[
          const SizedBox(height: 18),
          Text(
            error!,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: _red, fontSize: 12),
          ),
        ],
        const SizedBox(height: 34),
        if (isSuccess)
          FilledButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('传输完成'),
            style: FilledButton.styleFrom(
              backgroundColor: _blue,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          )
        else if (isFailed)
          OutlinedButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('关闭'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _red,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: Color(0xFFFFD2D8)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          )
        else ...[
          OutlinedButton.icon(
            onPressed: () {},
            icon: const Icon(Icons.pause_rounded, size: 18),
            label: const Text('暂停传输'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _blue,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: Color(0xFFCFE0FF)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('取消传输'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _red,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: Color(0xFFFFD2D8)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
        const Spacer(),
      ],
    );

    if (isDesktop) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
          child: _Card(padding: const EdgeInsets.all(28), child: content),
        ),
      );
    }
    return content;
  }
}

String _remainingTime(TransferProgress? progress) {
  if (progress == null || progress.speedBytesPerSecond <= 0) return '-';
  final remaining = progress.totalBytes - progress.sentBytes;
  if (remaining <= 0) return '0 秒';
  final seconds = (remaining / progress.speedBytesPerSecond).ceil();
  if (seconds < 60) return '$seconds 秒';
  return '${(seconds / 60).ceil()} 分钟';
}

class _ReceivePage extends StatelessWidget {
  const _ReceivePage({required this.isDesktop, required this.onBack});

  final bool isDesktop;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _BackTitle(
            title: '文件接收',
            isDesktop: isDesktop,
            onBack: onBack,
          ),
        ),
        const Spacer(),
        Container(
          width: 112,
          height: 112,
          decoration: BoxDecoration(
            color: const Color(0xFFEAF2FF),
            borderRadius: BorderRadius.circular(26),
          ),
          child: const Icon(Icons.folder_zip_rounded, color: _blue, size: 68),
        ),
        const SizedBox(height: 26),
        const Text(
          '来自 Brin 的 MacBook',
          style: TextStyle(color: _muted, fontSize: 15),
        ),
        const SizedBox(height: 8),
        const Text(
          '要发送文件给你',
          style: TextStyle(
            color: _ink,
            fontWeight: FontWeight.w800,
            fontSize: 17,
          ),
        ),
        const SizedBox(height: 26),
        _Card(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const _FileIcon(file: '项目文档.pdf', size: 42),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Text(
                      '项目文档.pdf',
                      style: TextStyle(
                        color: _ink,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text('12.5 MB', style: TextStyle(color: _muted)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: onBack,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _ink,
                  minimumSize: const Size.fromHeight(50),
                  side: const BorderSide(color: _line),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text('拒绝'),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: FilledButton(
                onPressed: onBack,
                style: FilledButton.styleFrom(
                  backgroundColor: _blue,
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text('接收'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Checkbox(value: false, onChanged: (_) {}),
            const Text('信任此设备', style: TextStyle(color: _muted)),
          ],
        ),
        const Spacer(),
      ],
    );

    if (isDesktop) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 640),
          child: _Card(padding: const EdgeInsets.all(28), child: content),
        ),
      );
    }
    return content;
  }
}

class _BackTitle extends StatelessWidget {
  const _BackTitle({
    required this.title,
    required this.isDesktop,
    required this.onBack,
  });

  final String title;
  final bool isDesktop;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        IconButton(
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
        ),
        Expanded(
          child: Text(
            title,
            textAlign: isDesktop ? TextAlign.left : TextAlign.center,
            style: TextStyle(
              color: _ink,
              fontSize: isDesktop ? 24 : 18,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        if (!isDesktop) const SizedBox(width: 48),
      ],
    );
  }
}

class _MobileHeader extends StatelessWidget {
  const _MobileHeader({required this.title, this.actions = const []});

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              color: _ink,
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        ...actions,
      ],
    );
  }
}

class _MyDeviceBanner extends StatelessWidget {
  const _MyDeviceBanner({required this.device, required this.onTap});

  final DeviceItem device;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF1F73F1), Color(0xFF6355EF)],
          ),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: _blue.withValues(alpha: 0.22),
              blurRadius: 18,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Row(
          children: [
            _DeviceIcon(device: device, size: 42, light: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${device.platform} · ${device.ip}',
                    style: const TextStyle(
                      color: Color(0xFFDDE8FF),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: Colors.white),
          ],
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            title,
            style: const TextStyle(
              color: _muted,
              fontWeight: FontWeight.w800,
              fontSize: 12,
            ),
          ),
        ),
        _Card(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var index = 0; index < children.length; index++) ...[
                children[index],
                if (index != children.length - 1)
                  const Divider(height: 1, indent: 56, color: _line),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingLeadingIcon extends StatelessWidget {
  const _SettingLeadingIcon(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFEAF2FF),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, color: _blue, size: 18),
    );
  }
}

class _SettingTextRow extends StatelessWidget {
  const _SettingTextRow({
    this.icon,
    required this.label,
    required this.value,
    this.actionLabel,
    this.onAction,
  });

  final IconData? icon;
  final String label;
  final String value;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final action = actionLabel == null
        ? null
        : TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              foregroundColor: onAction == null ? _muted : _blue,
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              actionLabel!,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (icon != null) ...[
            _SettingLeadingIcon(icon!),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: 8),
            action,
          ] else
            const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _SettingSwitchRow extends StatelessWidget {
  const _SettingSwitchRow({
    this.icon,
    required this.label,
    this.subtitle,
    required this.value,
    this.onChanged,
  });

  final IconData? icon;
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          if (icon != null) ...[
            _SettingLeadingIcon(icon!),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: enabled ? _ink : _muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: Colors.white,
            activeTrackColor: _blue,
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: const TextStyle(
        color: _ink,
        fontWeight: FontWeight.w800,
        fontSize: 14,
      ),
    );
  }
}

class _FileChoiceCard extends StatelessWidget {
  const _FileChoiceCard({required this.files, required this.onPickFile});

  final List<SelectedTransferFile> files;
  final Future<void> Function() onPickFile;

  @override
  Widget build(BuildContext context) {
    final fileCount = files.length;
    final firstFile = files.firstOrNull;
    final totalBytes = files.fold<int>(0, (total, file) => total + file.size);
    return _Card(
      padding: const EdgeInsets.all(14),
      child: InkWell(
        onTap: onPickFile,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _FileIcon(file: firstFile?.name ?? '选择文件', size: 42),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        firstFile == null
                            ? '点击选择要发送的文件'
                            : fileCount == 1
                            ? firstFile.name
                            : '已选择 $fileCount 个文件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _ink,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        firstFile == null
                            ? '支持选择多个文件，发送时按队列逐个上传'
                            : '${formatBytes(totalBytes)} · 队列发送',
                        style: const TextStyle(color: _muted),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: onPickFile,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(fileCount == 0 ? '选择' : '更换'),
                ),
              ],
            ),
            if (files.length > 1) ...[
              const SizedBox(height: 12),
              ...files.take(4).map((file) {
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.insert_drive_file_outlined,
                        color: _muted,
                        size: 16,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _ink, fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        file.displaySize,
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                    ],
                  ),
                );
              }),
              if (files.length > 4)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '还有 ${files.length - 4} 个文件等待发送',
                    style: const TextStyle(color: _muted, fontSize: 12),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TargetDeviceCard extends StatelessWidget {
  const _TargetDeviceCard({required this.device});

  final DeviceItem device;

  @override
  Widget build(BuildContext context) {
    return _Card(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          _DeviceIcon(device: device, size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  style: const TextStyle(
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(device.ip, style: const TextStyle(color: _muted)),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded, color: _muted),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(color: _ink, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          Text(
            value,
            style: const TextStyle(color: _blue, fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, color: _muted),
        ],
      ),
    );
  }
}

class _SegmentedTabs extends StatelessWidget {
  const _SegmentedTabs({
    required this.labels,
    required this.selectedIndex,
    required this.compact,
    this.onChanged,
  });

  final List<String> labels;
  final int selectedIndex;
  final bool compact;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: compact ? 38 : 42,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F6FA),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
        children: [
          for (var index = 0; index < labels.length; index++)
            Flexible(
              fit: compact ? FlexFit.tight : FlexFit.loose,
              child: InkWell(
                onTap: onChanged == null ? null : () => onChanged!(index),
                borderRadius: BorderRadius.circular(11),
                child: Container(
                  constraints: compact
                      ? null
                      : const BoxConstraints(minWidth: 88, maxWidth: 110),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: index == selectedIndex ? Colors.white : null,
                    borderRadius: BorderRadius.circular(11),
                    border: index == selectedIndex
                        ? Border.all(color: const Color(0xFFCFE0FF))
                        : null,
                  ),
                  child: Text(
                    labels[index],
                    style: TextStyle(
                      color: index == selectedIndex ? _blue : _muted,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StorageUsage extends StatelessWidget {
  const _StorageUsage();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: const LinearProgressIndicator(
            value: 2.5 / 15,
            minHeight: 5,
            backgroundColor: Color(0xFFE9EEF8),
            valueColor: AlwaysStoppedAnimation(_blue),
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          '2.5 GB / 15 GB',
          style: TextStyle(color: _muted, fontSize: 12),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, required this.padding});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: _ink.withValues(alpha: 0.035),
            blurRadius: 18,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF26A6FF), Color(0xFF215BFF)],
        ),
        borderRadius: BorderRadius.circular(size * 0.25),
        boxShadow: [
          BoxShadow(
            color: _blue.withValues(alpha: 0.28),
            blurRadius: 14,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      child: Icon(
        Icons.navigation_rounded,
        color: Colors.white,
        size: size * 0.58,
      ),
    );
  }
}

class _DeviceIcon extends StatelessWidget {
  const _DeviceIcon({
    required this.device,
    required this.size,
    this.light = false,
  });

  final DeviceItem device;
  final double size;
  final bool light;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: light
              ? [Colors.white.withValues(alpha: 0.34), Colors.white24]
              : [device.color.withValues(alpha: 0.92), device.color],
        ),
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: Icon(device.icon, color: Colors.white, size: size * 0.55),
    );
  }
}

class _FileIcon extends StatelessWidget {
  const _FileIcon({required this.file, required this.size});

  final String file;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = file.endsWith('.pdf')
        ? _red
        : file.endsWith('.zip')
        ? const Color(0xFFFFC327)
        : file.endsWith('.apk')
        ? const Color(0xFF8092FF)
        : const Color(0xFF5DA7FF);
    final icon = file.endsWith('.jpg') || file.endsWith('.mp4')
        ? Icons.image_rounded
        : file.endsWith('.zip')
        ? Icons.folder_zip_rounded
        : file.endsWith('.pdf')
        ? Icons.picture_as_pdf_rounded
        : Icons.insert_drive_file_rounded;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: Icon(icon, color: color, size: size * 0.56),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w800,
          fontSize: 11,
        ),
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton.outlined(
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      style: IconButton.styleFrom(
        foregroundColor: _ink,
        side: const BorderSide(color: _line),
      ),
    );
  }
}

class _WindowDots extends StatelessWidget {
  const _WindowDots();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        Icon(Icons.remove_rounded, color: _muted, size: 18),
        SizedBox(width: 10),
        Icon(Icons.crop_square_rounded, color: _muted, size: 14),
        SizedBox(width: 10),
        Icon(Icons.close_rounded, color: _muted, size: 18),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(
            color: _ink,
            fontWeight: FontWeight.w900,
            fontSize: 17,
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(color: _muted, fontSize: 12)),
      ],
    );
  }
}

// 设备列表使用的 UI 模型。它是 discovery 层数据和手动添加数据的统一展示形态。
class DeviceItem {
  const DeviceItem({
    required this.id,
    required this.name,
    required this.platform,
    required this.ip,
    required this.port,
    required this.color,
    required this.icon,
    this.identityPublicKey,
    this.identityFingerprint,
    this.local = false,
    this.trusted = false,
    this.manual = false,
    this.lastSeen,
  });

  final String id;
  final String name;
  final String platform;
  final String ip;
  final int port;
  final Color color;
  final IconData icon;
  final String? identityPublicKey;
  final String? identityFingerprint;
  final bool local;
  final bool trusted;
  final bool manual;
  final DateTime? lastSeen;

  // 发现服务会持续刷新 lastSeen；超过 15 秒没见到就视为离线，手动设备默认显示在线。
  bool get isOnline =>
      local ||
      manual ||
      lastSeen == null ||
      DateTime.now().difference(lastSeen!).inSeconds < 15;

  DeviceItem copyWith({
    String? id,
    String? name,
    String? platform,
    String? ip,
    int? port,
    Color? color,
    IconData? icon,
    String? identityPublicKey,
    String? identityFingerprint,
    bool? local,
    bool? trusted,
    bool? manual,
    DateTime? lastSeen,
  }) {
    return DeviceItem(
      id: id ?? this.id,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      color: color ?? this.color,
      icon: icon ?? this.icon,
      identityPublicKey: identityPublicKey ?? this.identityPublicKey,
      identityFingerprint: identityFingerprint ?? this.identityFingerprint,
      local: local ?? this.local,
      trusted: trusted ?? this.trusted,
      manual: manual ?? this.manual,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}

// 传输列表使用的 UI 模型，同时承载进行中任务和历史记录的展示字段。
class TransferItem {
  const TransferItem({
    required this.id,
    required this.file,
    required this.peer,
    required this.direction,
    required this.status,
    required this.transferredBytes,
    required this.totalBytes,
    required this.speedBytesPerSecond,
    required this.updatedAt,
    this.error,
  });

  final String id;
  final String file;
  final String peer;
  final TransferItemDirection direction;
  final TransferItemStatus status;
  final int transferredBytes;
  final int totalBytes;
  final double speedBytesPerSecond;
  final DateTime updatedAt;
  final String? error;

  bool get active => status == TransferItemStatus.running;

  double get progress {
    if (totalBytes <= 0) return 0;
    return (transferredBytes / totalBytes).clamp(0, 1);
  }

  String get meta {
    return direction == TransferItemDirection.send ? '发送到 $peer' : '来自 $peer';
  }

  String get trailing {
    return switch (status) {
      TransferItemStatus.running => '${(progress * 100).round()}%',
      TransferItemStatus.completed => '已完成',
      TransferItemStatus.failed => '已失败',
    };
  }

  String get detail {
    final sizeLabel = formatBytes(totalBytes);
    return switch (status) {
      TransferItemStatus.running =>
        '${formatBytes(transferredBytes)} / $sizeLabel · ${formatBytes(speedBytesPerSecond.round())}/s · 剩余 ${_remainingTimeByValues(totalBytes, transferredBytes, speedBytesPerSecond)}',
      TransferItemStatus.completed =>
        '$sizeLabel · ${direction == TransferItemDirection.send ? '发送完成' : '接收完成'}',
      TransferItemStatus.failed =>
        '$sizeLabel · ${_shortTransferError(error) ?? '传输失败'}',
    };
  }

  Color get statusColor {
    return switch (status) {
      TransferItemStatus.running => _blue,
      TransferItemStatus.completed => _green,
      TransferItemStatus.failed => _red,
    };
  }

  IconData get statusIcon {
    return switch (status) {
      TransferItemStatus.running => Icons.pause_circle_outline,
      TransferItemStatus.completed => Icons.check_circle,
      TransferItemStatus.failed => Icons.error_outline_rounded,
    };
  }

  TransferItem copyWith({
    String? id,
    String? file,
    String? peer,
    TransferItemDirection? direction,
    TransferItemStatus? status,
    int? transferredBytes,
    int? totalBytes,
    double? speedBytesPerSecond,
    DateTime? updatedAt,
    String? error,
  }) {
    return TransferItem(
      id: id ?? this.id,
      file: file ?? this.file,
      peer: peer ?? this.peer,
      direction: direction ?? this.direction,
      status: status ?? this.status,
      transferredBytes: transferredBytes ?? this.transferredBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      speedBytesPerSecond: speedBytesPerSecond ?? this.speedBytesPerSecond,
      updatedAt: updatedAt ?? this.updatedAt,
      error: error ?? this.error,
    );
  }
}

Future<void> _recordFinishedTransfer(TransferItem item) async {
  if (item.active) return;
  try {
    await TransferHistoryStore().add(_historyRecordFromTransferItem(item));
  } catch (_) {
    // Persisted history should never interrupt the transfer flow.
  }
}

// UI 模型和持久化模型分开，方便以后历史记录扩展字段而不影响页面状态。
TransferHistoryRecord _historyRecordFromTransferItem(TransferItem item) {
  return TransferHistoryRecord(
    id: item.id,
    fileName: item.file,
    peer: item.peer,
    direction: switch (item.direction) {
      TransferItemDirection.send => TransferHistoryDirection.send,
      TransferItemDirection.receive => TransferHistoryDirection.receive,
    },
    status: switch (item.status) {
      TransferItemStatus.completed => TransferHistoryStatus.completed,
      TransferItemStatus.failed => TransferHistoryStatus.failed,
      TransferItemStatus.running => TransferHistoryStatus.failed,
    },
    transferredBytes: item.transferredBytes,
    totalBytes: item.totalBytes,
    updatedAt: item.updatedAt,
    error: item.error,
  );
}

TransferItem _transferItemFromHistoryRecord(TransferHistoryRecord record) {
  final totalBytes = record.totalBytes <= 0
      ? record.transferredBytes
      : record.totalBytes;
  return TransferItem(
    id: record.id,
    file: record.fileName,
    peer: record.peer,
    direction: switch (record.direction) {
      TransferHistoryDirection.send => TransferItemDirection.send,
      TransferHistoryDirection.receive => TransferItemDirection.receive,
    },
    status: switch (record.status) {
      TransferHistoryStatus.completed => TransferItemStatus.completed,
      TransferHistoryStatus.failed => TransferItemStatus.failed,
    },
    transferredBytes: record.transferredBytes,
    totalBytes: totalBytes,
    speedBytesPerSecond: 0,
    updatedAt: record.updatedAt,
    error: record.error,
  );
}

// 本机发现快照转成设备卡片模型。
DeviceItem _deviceFromSnapshot(DiscoverySnapshot snapshot) {
  final style = _deviceStyle(snapshot.localDeviceType);
  return DeviceItem(
    id: snapshot.localDeviceId,
    name: snapshot.localDeviceName,
    platform: _deviceTypeLabel(snapshot.localDeviceType),
    ip: snapshot.localIp,
    port: 53318,
    color: style.color,
    icon: style.icon,
    local: true,
    trusted: true,
    lastSeen: DateTime.now(),
    identityPublicKey: snapshot.identityPublicKey,
    identityFingerprint: snapshot.identityFingerprint,
  );
}

// 远端发现结果转成设备卡片模型。
DeviceItem _deviceFromDiscovery(DiscoveredDevice device) {
  final style = _deviceStyle(device.deviceType);
  return DeviceItem(
    id: device.deviceId,
    name: device.deviceName,
    platform: _deviceTypeLabel(device.deviceType),
    ip: device.ip,
    port: device.port,
    color: style.color,
    icon: style.icon,
    trusted: device.trusted,
    manual: device.manual,
    lastSeen: device.lastSeen,
    identityPublicKey: device.identityPublicKey,
    identityFingerprint: device.identityFingerprint,
  );
}

List<DeviceItem> _upsertDevice(List<DeviceItem> devices, DeviceItem next) {
  // 同一台设备可能通过设备 id 或 ip:port 被重复发现，这里统一做合并。
  final index = devices.indexWhere((device) {
    if (device.local && next.local) return true;
    if (device.id == next.id) return true;
    return device.ip == next.ip && device.port == next.port;
  });
  if (index == -1) return [...devices, next];
  final updated = [...devices];
  updated[index] = updated[index].copyWith(
    id: next.id,
    name: next.name,
    platform: next.platform,
    ip: next.ip,
    port: next.port,
    color: next.color,
    icon: next.icon,
    identityPublicKey: next.identityPublicKey,
    identityFingerprint: next.identityFingerprint,
    local: next.local,
    // trusted/manual 一旦由用户确认，不因为后续广播缺少字段而丢失。
    trusted: next.trusted || updated[index].trusted,
    manual: next.manual || updated[index].manual,
    lastSeen: next.lastSeen,
  );
  return updated;
}

List<TransferItem> _updateTransfer(
  List<TransferItem> transfers,
  String id,
  TransferItem Function(TransferItem item) update,
) {
  // 保持列表不可变更新，方便 Flutter 识别状态变化并重建相关组件。
  return [for (final item in transfers) item.id == id ? update(item) : item];
}

List<TransferItem> _filteredTransfers(
  List<TransferItem> transfers,
  int selectedIndex,
) {
  // 传输页包含进行中和已结束任务；历史页只看结束任务。
  final sorted = [...transfers]
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return switch (selectedIndex) {
    1 =>
      sorted
          .where((item) => item.status == TransferItemStatus.running)
          .toList(),
    2 =>
      sorted
          .where((item) => item.status == TransferItemStatus.completed)
          .toList(),
    3 =>
      sorted.where((item) => item.status == TransferItemStatus.failed).toList(),
    _ => sorted,
  };
}

List<TransferItem> _filteredHistory(
  List<TransferItem> transfers,
  int selectedIndex,
) {
  final finished =
      transfers
          .where((item) => item.status != TransferItemStatus.running)
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  return switch (selectedIndex) {
    1 =>
      finished
          .where((item) => item.direction == TransferItemDirection.send)
          .toList(),
    2 =>
      finished
          .where((item) => item.direction == TransferItemDirection.receive)
          .toList(),
    _ => finished,
  };
}

String _transferFilterLabel(int selectedIndex) {
  return switch (selectedIndex) {
    1 => '进行中',
    2 => '已完成',
    3 => '已失败',
    _ => '全部',
  };
}

String _historyFilterLabel(int selectedIndex) {
  return switch (selectedIndex) {
    1 => '发送',
    2 => '接收',
    _ => '全部',
  };
}

String _historyStatusLabel(TransferItemStatus status) {
  return switch (status) {
    TransferItemStatus.completed => '成功',
    TransferItemStatus.failed => '失败',
    TransferItemStatus.running => '进行中',
  };
}

String _historyTimeLabel(DateTime time) {
  final now = DateTime.now();
  final local = time.toLocal();
  final isToday =
      now.year == local.year &&
      now.month == local.month &&
      now.day == local.day;
  final yesterday = now.subtract(const Duration(days: 1));
  final isYesterday =
      yesterday.year == local.year &&
      yesterday.month == local.month &&
      yesterday.day == local.day;
  final minute = local.minute.toString().padLeft(2, '0');
  final clock = '${local.hour}:$minute';
  if (isToday) return '今天 $clock';
  if (isYesterday) return '昨天 $clock';
  return '${local.month}/${local.day} $clock';
}

String _savePathLabel({
  required bool isDesktop,
  required String? saveDirectory,
}) {
  final custom = saveDirectory?.trim();
  if (custom != null && custom.isNotEmpty) return custom;
  return isDesktop ? 'Downloads / AirLink' : '应用目录 / AirLink';
}

String _trustedDeviceMeta(TrustedDeviceIdentity device) {
  final ip = device.lastIp?.trim();
  if (ip != null && ip.isNotEmpty) return '$ip · ${device.fingerprint}';
  return device.fingerprint;
}

String _receivePolicyLabel({
  required bool autoReceive,
  required bool askBeforeReceive,
  required bool trustReceive,
}) {
  if (!autoReceive) return '拒绝所有接收请求';
  if (trustReceive && askBeforeReceive) return '信任设备自动接收，陌生设备询问';
  if (trustReceive && !askBeforeReceive) return '仅信任设备自动接收';
  if (askBeforeReceive) return '每次接收前询问';
  return '陌生设备默认拒绝';
}

String _remainingTimeByValues(
  int totalBytes,
  int transferredBytes,
  double speedBytesPerSecond,
) {
  if (speedBytesPerSecond <= 0) return '-';
  final remaining = totalBytes - transferredBytes;
  if (remaining <= 0) return '0 秒';
  final seconds = (remaining / speedBytesPerSecond).ceil();
  if (seconds < 60) return '$seconds 秒';
  return '${(seconds / 60).ceil()} 分钟';
}

String? _shortTransferError(String? error) {
  if (error == null || error.trim().isEmpty) return null;
  final normalized = error.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= 42) return normalized;
  return '${normalized.substring(0, 42)}...';
}

({Color color, IconData icon}) _deviceStyle(DiscoveredDeviceType type) {
  return switch (type) {
    DiscoveredDeviceType.android => (
      color: const Color(0xFF25C783),
      icon: Icons.phone_android_rounded,
    ),
    DiscoveredDeviceType.ios => (
      color: const Color(0xFF7464F2),
      icon: Icons.phone_iphone_rounded,
    ),
    DiscoveredDeviceType.macos => (
      color: const Color(0xFF2B6DF6),
      icon: Icons.laptop_mac_rounded,
    ),
    DiscoveredDeviceType.windows => (
      color: const Color(0xFF13B8E8),
      icon: Icons.desktop_windows_rounded,
    ),
    DiscoveredDeviceType.linux => (
      color: const Color(0xFFFFB020),
      icon: Icons.computer_rounded,
    ),
    DiscoveredDeviceType.web => (
      color: const Color(0xFF5DA7FF),
      icon: Icons.language_rounded,
    ),
    DiscoveredDeviceType.unknown => (
      color: const Color(0xFF64748B),
      icon: Icons.devices_other_rounded,
    ),
  };
}

String _deviceTypeLabel(DiscoveredDeviceType type) {
  return switch (type) {
    DiscoveredDeviceType.android => 'Android',
    DiscoveredDeviceType.ios => 'iOS',
    DiscoveredDeviceType.macos => 'macOS',
    DiscoveredDeviceType.windows => 'Windows',
    DiscoveredDeviceType.linux => 'Linux',
    DiscoveredDeviceType.web => 'Web',
    DiscoveredDeviceType.unknown => '未知设备',
  };
}

const _defaultLocalDevice = DeviceItem(
  id: 'local-pending',
  name: '本机设备',
  platform: 'AirLink',
  ip: '检测中',
  port: 53318,
  color: Color(0xFF2B6DF6),
  icon: Icons.devices_rounded,
  local: true,
);
