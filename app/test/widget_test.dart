import 'package:campus_royale/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('LobbyScreen renders Campus Royale launch controls', (tester) async {
    await tester.pumpWidget(const CampusRoyaleApp());
    expect(find.text('CAMPUS ROYALE'), findsOneWidget);
    expect(find.text('DEPLOY TO CAMPUS'), findsOneWidget);
  });
}
