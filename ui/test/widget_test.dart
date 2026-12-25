import 'package:flutter_test/flutter_test.dart';
import 'package:lae_ui/main.dart';
import 'package:lae_ui/models/emulator_config.dart';
import 'package:lae_ui/models/keymap_model.dart';
import 'package:lae_ui/theme/win11_theme.dart';
import 'package:lae_ui/widgets/keymap_editor.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Shell renders Win11 titlebar and rail', (tester) async {
    await tester.pumpWidget(const LaeApp(autoStartVm: false));
    expect(find.text('Oh-My-ArknightsEmu — crDroid 13.1'), findsOneWidget);
    expect(find.text('正在准备运行环境...'), findsOneWidget);
  });

  test('EmulatorConfig persists M5.5 HUD and recording defaults', () {
    const cfg = EmulatorConfig();
    expect(cfg.hudVisible, isTrue);
    expect(cfg.hudOpacity, closeTo(0.55, 0.001));
    expect(cfg.recordFps, 60);
    expect(cfg.recordBitrateMbps, 16);
    expect(cfg.keymapPath, EmulatorConfig.defaultKeymapPath);

    final roundTrip = EmulatorConfig.fromJson(cfg.toJson());
    expect(roundTrip.hudVisible, isTrue);
    expect(roundTrip.hudOpacity, closeTo(0.55, 0.001));
    expect(roundTrip.recordFps, 60);
    expect(roundTrip.recordBitrateMbps, 16);
    expect(roundTrip.keymapPath, EmulatorConfig.defaultKeymapPath);

    // Migrates empty legacy M5.4 keymapPath to default Arknights profile.
    final migrated = EmulatorConfig.fromJson({'keymapPath': ''});
    expect(migrated.keymapPath, EmulatorConfig.defaultKeymapPath);
  });

  test('KeymapProfileModel default Arknights preset builds valid HUD items', () {
    final profile = KeymapProfileModel.arknightsDefault();
    final json = profile.toJson();
    final parsed = KeymapProfileModel.fromJson(json);
    expect(parsed.bindings.length, profile.bindings.length);
    final hudItems = parsed.toHudItems();
    expect(hudItems, isNotEmpty);
    for (final item in hudItems) {
      expect(item.containsKey('kind'), isTrue);
      expect(item.containsKey('keyLabel'), isTrue);
      expect(item.containsKey('x'), isTrue);
      expect(item.containsKey('y'), isTrue);
    }
  });

  testWidgets(
      'KeymapEditorOverlay drag moves only dragged node when guides appear',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final initial = KeymapProfileModel.arknightsDefault();
    KeymapProfileModel? saved;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KeymapEditorOverlay(
            palette: Win11Palette.dark,
            initialProfile: initial,
            profileFiles: const [r'profiles\arknights.json'],
            activeProfilePath: r'profiles\arknights.json',
            hudVisible: true,
            hudOpacity: 0.55,
            onHudConfigChanged: (_, _) {},
            onSelectProfileFile: (_) {},
            onSave: (p, _) => saved = p,
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final skillFinder = find.byKey(const ValueKey('point_skill'));
    final retreatFinder = find.byKey(const ValueKey('point_retreat'));
    final pauseFinder = find.byKey(const ValueKey('point_pause'));
    final speedFinder = find.byKey(const ValueKey('point_speed_2x'));

    expect(skillFinder, findsOneWidget);
    expect(retreatFinder, findsOneWidget);
    expect(pauseFinder, findsOneWidget);
    expect(speedFinder, findsOneWidget);

    final origPausePos = tester.getCenter(pauseFinder);
    final origSpeedPos = tester.getCenter(speedFinder);
    final origRetreatPos = tester.getCenter(retreatFinder);
    final skillStart = tester.getCenter(skillFinder);

    // Drag 'skill' (x=0.725, y=0.655) horizontally straight across the 0.5 center guide line.
    final gesture = await tester.startGesture(skillStart);
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    // All non-dragged nodes must stay at their exact original screen positions.
    expect(tester.getCenter(pauseFinder), origPausePos);
    expect(tester.getCenter(speedFinder), origSpeedPos);
    expect(tester.getCenter(retreatFinder), origRetreatPos);

    // Save and verify exact JSON coordinates: only 'skill' moved.
    await tester.tap(find.text('保存并生效'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    final byId = {for (final b in saved!.bindings) b.id: b};
    expect(byId['pause']!.x, closeTo(0.945, 0.001));
    expect(byId['pause']!.y, closeTo(0.068, 0.001));
    expect(byId['speed_2x']!.x, closeTo(0.878, 0.001));
    expect(byId['speed_2x']!.y, closeTo(0.068, 0.001));
    expect(byId['retreat']!.x, closeTo(0.315, 0.001));
    expect(byId['retreat']!.y, closeTo(0.425, 0.001));
    expect(byId['skill']!.x, lessThan(0.50));
    expect(byId['skill']!.y, closeTo(0.655, 0.01));
  });
}
