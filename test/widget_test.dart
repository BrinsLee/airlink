import 'package:airlink/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows the AirLink device dashboard', (tester) async {
    await tester.pumpWidget(const AirLinkApp());
    await tester.pump();

    expect(find.text('AirLink'), findsOneWidget);
    expect(find.text('附近设备'), findsOneWidget);
    expect(find.text('本机设备'), findsWidgets);
    expect(find.text('Galaxy S24 Ultra'), findsNothing);
  });

  testWidgets('opens send flow from a nearby device', (tester) async {
    await tester.pumpWidget(const AirLinkApp());

    await _addManualDevice(tester, name: '客厅电脑', ip: '192.168.1.66');
    await tester.enterText(find.byType(TextField).first, '客厅');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.file_upload_outlined).first);
    await tester.pumpAndSettle();

    expect(find.text('发送文件'), findsOneWidget);
    expect(find.text('开始发送'), findsOneWidget);

    expect(find.text('点击选择要发送的文件'), findsOneWidget);
    expect(find.text('按顺序逐个上传'), findsOneWidget);
    expect(find.text('开始发送'), findsOneWidget);
  });

  testWidgets('filters devices by search text', (tester) async {
    await tester.pumpWidget(const AirLinkApp());

    await _addManualDevice(tester, name: '客厅电脑', ip: '192.168.1.66');
    await tester.enterText(find.byType(TextField).first, '客厅');
    await tester.pump();

    expect(find.text('客厅电脑'), findsOneWidget);
    expect(find.text('Galaxy S24 Ultra'), findsNothing);
  });

  testWidgets('adds a manual device from the device page', (tester) async {
    await tester.pumpWidget(const AirLinkApp());

    await _addManualDevice(tester, name: '客厅电脑', ip: '192.168.1.66');
    await tester.enterText(find.byType(TextField).first, '客厅');
    await tester.pump();

    expect(find.text('客厅电脑'), findsOneWidget);
    expect(find.textContaining('192.168.1.66'), findsOneWidget);
  });

  testWidgets('transfer page starts empty and filters each tab', (
    tester,
  ) async {
    await tester.pumpWidget(const AirLinkApp());
    await tester.pump();

    await tester.tap(find.text('传输'));
    await tester.pumpAndSettle();

    expect(find.text('暂无传输任务'), findsOneWidget);
    expect(find.text('video_2024.mp4'), findsNothing);
    expect(find.text('设计稿.zip'), findsNothing);
    expect(find.text('Galaxy S24 Ultra'), findsNothing);

    await tester.tap(find.text('进行中'));
    await tester.pump();
    expect(find.text('暂无进行中任务'), findsOneWidget);

    await tester.tap(find.text('已完成'));
    await tester.pump();
    expect(find.text('暂无已完成任务'), findsOneWidget);

    await tester.tap(find.text('已失败'));
    await tester.pump();
    expect(find.text('暂无已失败任务'), findsOneWidget);
  });

  testWidgets('history page starts empty and filters each tab', (tester) async {
    await tester.pumpWidget(const AirLinkApp());
    await tester.pump();

    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();

    expect(find.text('暂无历史记录'), findsOneWidget);
    expect(find.text('video_2024.mp4'), findsNothing);
    expect(find.text('设计稿.zip'), findsNothing);
    expect(find.text('Galaxy S24 Ultra'), findsNothing);

    await tester.tap(find.text('发送'));
    await tester.pump();
    expect(find.text('暂无发送记录'), findsOneWidget);

    await tester.tap(find.text('接收'));
    await tester.pump();
    expect(find.text('暂无接收记录'), findsOneWidget);
  });

  testWidgets('settings page shows real receive and security controls', (
    tester,
  ) async {
    await tester.pumpWidget(const AirLinkApp());
    await tester.pump();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    expect(find.text('设备名称'), findsOneWidget);
    expect(find.text('本机 IP'), findsOneWidget);
    expect(find.text('保存路径'), findsOneWidget);
    expect(find.text('应用目录 / AirLink'), findsOneWidget);
    expect(find.text('允许接收文件'), findsOneWidget);
    expect(find.text('接收文件时询问我'), findsOneWidget);
    expect(find.text('信任设备自动接收'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('可信设备'),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(find.text('可信设备'), findsOneWidget);
    expect(find.text('暂无可信设备'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('使用授权令牌'),
      180,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();

    expect(find.text('使用授权令牌'), findsOneWidget);
    expect(find.text('端到端加密'), findsOneWidget);
  });

  testWidgets('settings page can rename the local device', (tester) async {
    await tester.pumpWidget(const AirLinkApp());
    await tester.pump();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, '修改').first);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField), '书房 Mac');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(find.text('书房 Mac'), findsWidgets);
  });
}

Future<void> _addManualDevice(
  WidgetTester tester, {
  required String name,
  required String ip,
}) async {
  await tester.tap(find.byIcon(Icons.add_circle_outline_rounded));
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();

  await tester.enterText(find.byType(TextFormField).first, name);
  await tester.enterText(find.byType(TextFormField).last, ip);
  await tester.pump();
  final addButton = find.widgetWithText(FilledButton, '添加');
  await tester.ensureVisible(addButton);
  await tester.tap(addButton);
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}
