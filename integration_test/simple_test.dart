import 'package:flutter_test/flutter_test.dart';
import 'package:dreamisle/main.dart';
import 'package:dreamisle/src/rust/frb_generated.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  testWidgets('Dreamisle boots and initializes Rust player', (tester) async {
    final controller = PlayerController();
    await controller.attach();
    await tester.pumpWidget(DreamisleApp(controller: controller));
    expect(find.textContaining('Dreamisle'), findsWidgets);
    controller.dispose();
  });
}
