import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wow_chat/features/gallery/vault_importer.dart';

void main() {
  late VaultImporter importer;
  late List<String> log;
  setUp(() {
    importer = VaultImporter();
    log = [];
  });

  VaultImportSource source(String id, {bool fails = false, Future<void>? wait}) =>
      VaultImportSource(
        assetId: id,
        save: () async {
          await wait;
          if (fails) throw StateError('unreadable');
          log.add('save $id');
        },
      );

  Future<void> run(List<VaultImportSource> s,
          {bool may = true, List<String> Function(List<String>)? delete}) =>
      importer.run(
        s,
        mayDelete: () async {
          log.add('ask');
          return may;
        },
        deleteOriginals: (ids) async {
          log.add('delete ${ids.join(',')}');
          return delete == null ? ids : delete(ids);
        },
      );

  test('saves everything before asking for access or deleting', () async {
    await run([source('a'), source('b')]);
    expect(log, ['save a', 'save b', 'ask', 'delete a,b']);
    expect(importer.status.value.message, isEmpty);
  });

  test('one unreadable item is reported, kept in the gallery, and does not stop the rest',
      () async {
    await run([source('a', fails: true), source('b')]);
    expect(log, ['save b', 'ask', 'delete b']);
    expect(importer.status.value.message, contains('1 item couldn’t be hidden'));
    importer.dismiss();
    expect(importer.status.value.message, isEmpty);
  });

  test('nothing saved: never touches the originals', () async {
    await run([source('a', fails: true)]);
    expect(log, isEmpty);
  });

  test('says so when originals stay behind', () async {
    await run([source('a')], may: false);
    expect(log, ['save a', 'ask']);
    expect(importer.status.value.stillInGallery, 1);
    await run([source('b')], delete: (_) => throw StateError('denied'));
    expect(importer.status.value.stillInGallery, 1);
  });

  testWidgets('finishes after the screen that started it is closed', (tester) async {
    final gate = Completer<void>();
    await tester.pumpWidget(MaterialApp(
      home: ValueListenableBuilder<VaultImportStatus>(
        valueListenable: importer.status,
        builder: (_, s, __) => Text('running ${s.running}'),
      ),
    ));
    final job = run([source('a', wait: gate.future)]);
    await tester.pump();
    expect(find.text('running true'), findsOneWidget);
    await tester.pumpWidget(const SizedBox()); // auto-lock or tab switch
    gate.complete();
    await job;
    expect(log, ['save a', 'ask', 'delete a']);
  });
}
