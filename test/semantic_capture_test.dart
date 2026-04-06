import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:revrag_monitoring_demo/screen_capture_service.dart';

void main() {
  testWidgets('buildSemanticScreenSnapshot keeps controls out of generic text',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: const Text('Review & Pay'),
          ),
          body: Column(
            children: [
              const Text('Order Items (2)'),
              ElevatedButton(
                onPressed: () {},
                child: const Text('PAY SECURELY NOW'),
              ),
              TextFormField(
                decoration: InputDecoration(labelText: 'Card Number'),
              ),
              CheckboxListTile(
                value: true,
                onChanged: (_) {},
                title: const Text('Demo tracking toggle'),
              ),
            ],
          ),
        ),
      ),
    );

    final scaffold = tester.element(find.byType(Scaffold));
    final snapshot = buildSemanticScreenSnapshot(
      scaffold,
      screenName: 'PAYMENT_SCREEN',
    );

    final jsonString = jsonEncode(snapshot);

    expect(snapshot['screen'], 'PAYMENT_SCREEN');
    expect(snapshot['semantic']['title'], 'Review & Pay');

    final semantic = snapshot['semantic'] as Map<String, dynamic>;
    expect(semantic['buttons'], isA<List>());
    expect(semantic['checkboxes'], isA<List>());
    expect((semantic['buttons'] as List).length, 1);
    expect((semantic['checkboxes'] as List).length, 1);
    expect((semantic['checkboxes'] as List).first, containsPair('checked', true));
    expect((semantic['fields'] as List).first, containsPair('label', 'Card Number'));
    expect((semantic['texts'] as List), isNot(contains('PAY SECURELY NOW')));
    expect((semantic['texts'] as List), isNot(contains('Demo tracking toggle')));
    expect(semantic.containsKey('actions'), isFalse);
    expect(semantic.containsKey('toggles'), isFalse);
    expect(jsonString.contains('Stack'), isFalse);
    expect(jsonString.contains('Padding'), isFalse);
    expect(jsonString.contains('DecoratedBoxTransition'), isFalse);
  });

  testWidgets('buildSemanticScreenSnapshot captures payment controls distinctly',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('Review & Pay')),
          body: Column(
            children: [
              const Text('Order Items (2)'),
              const ListTile(
                title: Text('RevRag Pro License'),
                subtitle: Text('\$99.00'),
              ),
              const ListTile(
                title: Text('AI Storage Addon'),
                subtitle: Text('\$15.00'),
              ),
              OutlinedButton(
                onPressed: () {},
                child: const Text('APPLY'),
              ),
              FilledButton(
                onPressed: () {},
                child: const Text('PAY SECURELY NOW'),
              ),
            ],
          ),
        ),
      ),
    );

    final scaffold = tester.element(find.byType(Scaffold));
    final snapshot = buildSemanticScreenSnapshot(
      scaffold,
      screenName: 'PAYMENT_SCREEN',
    );

    final semantic = snapshot['semantic'] as Map<String, dynamic>;
    expect((semantic['buttons'] as List).length, 2);
    expect((semantic['lists'] as List).length, 2);
    expect((semantic['texts'] as List), contains('Order Items (2)'));
    expect((semantic['texts'] as List), isNot(contains('Review & Pay')));
    expect((semantic['texts'] as List), isNot(contains('APPLY')));
    expect((semantic['texts'] as List), isNot(contains('PAY SECURELY NOW')));
    expect(semantic.containsKey('actions'), isFalse);
    expect(semantic.containsKey('toggles'), isFalse);
  });
}
