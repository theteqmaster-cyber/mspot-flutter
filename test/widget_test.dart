import 'package:flutter_test/flutter_test.dart';
import 'package:mspot_flutter/main.dart';

void main() {
  testWidgets('MSpotNativeApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MSpotNativeApp());
    expect(find.text('MSpot'), findsWidgets);
  });
}
