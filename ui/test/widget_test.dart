import 'package:flutter_test/flutter_test.dart';
import 'package:lae_ui/main.dart';

void main() {
  testWidgets('Shell renders Win11 titlebar and rail', (tester) async {
    await tester.pumpWidget(const LaeApp(autoStartVm: false));
    expect(find.text('Oh-My-ArknightsEmu — crDroid 13.1'), findsOneWidget);
    expect(find.text('正在准备运行环境...'), findsOneWidget);
  });
}
