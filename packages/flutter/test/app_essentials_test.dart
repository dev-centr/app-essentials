import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:app_essentials/app_essentials.dart';

void main() {
  testWidgets('UpdatesAndDiagnosticsSection renders all 3 required bands', (tester) async {
    final ctrl = AppEssentialsController(
      const AppEssentialsConfig(
        appId: 'demo-flutter',
        appName: 'DemoFlutter',
        version: '0.1.0',
        repoSlug: 'dev-centr/demo',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: UpdatesAndDiagnosticsSection(controller: ctrl),
          ),
        ),
      ),
    );
    expect(find.text('Version & Updates'), findsOneWidget);
    expect(find.text('Check for updates'), findsOneWidget);
    expect(find.text('Debug Information'), findsOneWidget);
    expect(find.text('Copy debug info'), findsOneWidget);
    expect(find.text('Application Logs'), findsOneWidget);
    expect(find.text('Open log file'), findsOneWidget);
    expect(find.text('Open logs folder'), findsOneWidget);
  });
}
