import 'dart:io';

import 'package:christian_companion_app/core/bible/bible_models.dart';
import 'package:christian_companion_app/core/bible/bible_reference_parser.dart';
import 'package:christian_companion_app/core/bible/bible_repository.dart';
import 'package:christian_companion_app/core/bible/bible_store.dart';
import 'package:christian_companion_app/core/bible/bible_sync.dart';
import 'package:christian_companion_app/features/bible/bible_screen.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_bible_api.dart';

void main() {
  group('Bible models', () {
    test('parse contract JSON with cont, wj, null prev/next, unknown fields', () {
      final json = {
        'version': 'BSB',
        'edition': 'ed1',
        'book': 'JHN',
        'bookName': 'John',
        'chapter': 1,
        'unknownTopLevel': 42,
        'blocks': [
          {'type': 'heading', 'text': 'The Light', 'extra': true},
          {
            'type': 'paragraph',
            'items': [
              {
                'v': 1,
                'text': 'Morning light shines.',
                'wj': [
                  [0, 7],
                ],
              },
            ],
          },
          {
            'type': 'poetry',
            'indent': 2,
            'items': [
              {'v': 2, 'text': 'Line one.'},
              {'v': 2, 'text': 'Line two.', 'cont': true},
            ],
          },
          {'type': 'break'},
        ],
        'verses': {'1': 'Morning light shines.', '2': 'Line one. Line two.'},
        'attribution': 'Public domain.',
        'prev': null,
        'next': {'book': 'JHN', 'chapter': 2},
      };

      final ch = BibleChapter.fromJson(json);
      expect(ch.version, 'BSB');
      expect(ch.prev, isNull);
      expect(ch.next, const BibleChapterRef(book: 'JHN', chapter: 2));
      expect(ch.blocks.length, 4);
      expect(ch.blocks[1].items.first.wj.single.start, 0);
      expect(ch.blocks[1].items.first.wj.single.end, 7);
      expect(ch.blocks[2].indent, 2);
      expect(ch.blocks[2].items[1].cont, isTrue);
    });

    test('rejects malformed JSON with BibleFormatException', () {
      expect(
        () => BibleChapter.fromJson({'version': 'BSB'}),
        throwsA(isA<BibleFormatException>()),
      );
      expect(
        () => BibleBlock.fromJson({'type': 'unknown_block'}),
        throwsA(isA<BibleFormatException>()),
      );
      expect(
        () => BibleAnnotation.fromJson({'id': 'x', 'kind': 'invalid'}),
        throwsA(isA<BibleFormatException>()),
      );
    });
  });

  group('Bible reference parser', () {
    const books = defaultBibleCanonBooks;
    final cases = <({String input, String? book, int? ch, int? v, int? end})>[
      (input: 'John 3:16', book: 'JHN', ch: 3, v: 16, end: null),
      (input: 'jn 3', book: 'JHN', ch: 3, v: null, end: null),
      (input: '1 Cor 13:4-7', book: '1CO', ch: 13, v: 4, end: 7),
      (input: '1co 13:4–7', book: '1CO', ch: 13, v: 4, end: 7),
      (input: 'Ps 23', book: 'PSA', ch: 23, v: null, end: null),
      (input: 'Psalm 23:1-3', book: 'PSA', ch: 23, v: 1, end: 3),
      (input: 'Proverbs 3:5-6', book: 'PRO', ch: 3, v: 5, end: 6),
      (input: 'Génesis 1:1', book: 'GEN', ch: 1, v: 1, end: null),
      (input: 'Gen 1', book: 'GEN', ch: 1, v: null, end: null),
      (input: 'Mat 1:1', book: 'MAT', ch: 1, v: 1, end: null),
      (input: 'Rev 22:21', book: 'REV', ch: 22, v: 21, end: null),
      (input: '2 Cor 5:17', book: '2CO', ch: 5, v: 17, end: null),
      (input: '1 John 4:8', book: '1JN', ch: 4, v: 8, end: null),
      (input: 'Jude 1:24', book: 'JUD', ch: 1, v: 24, end: null),
      (input: 'John 999', book: null, ch: null, v: null, end: null),
      (input: 'John 3:5-2', book: null, ch: null, v: null, end: null),
      (input: 'NotABook 1:1', book: null, ch: null, v: null, end: null),
    ];

    test('parses >= 15 reference cases accurately', () {
      expect(cases.length, greaterThanOrEqualTo(15));
      for (final c in cases) {
        final parsed = parseBibleReference(c.input, books, versionId: 'BSB');
        if (c.book == null) {
          expect(parsed, isNull, reason: 'Expected null for "${c.input}"');
        } else {
          expect(parsed, isNotNull, reason: 'Expected match for "${c.input}"');
          expect(parsed!.book, c.book);
          expect(parsed.chapter, c.ch);
          expect(parsed.verse, c.v);
          expect(parsed.verseEnd, c.end);
        }
      }
    });

    test('accent-insensitive alias matching (salmos 23:1)', () {
      const spanishBooks = [
        BibleBook(
          id: 'PSA',
          name: 'Salmos',
          shortName: 'Sal',
          testament: 'OT',
          chapters: 150,
          aliases: ['Sálmos'],
        ),
      ];
      final parsed = parseBibleReference('salmos 23:1', spanishBooks);
      expect(parsed?.book, 'PSA');
      expect(parsed?.chapter, 23);
      expect(parsed?.verse, 1);
    });
  });

  group('BibleRepository & BibleStore', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('bible_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    test('LRU cache evicts oldest beyond maxCachedChapters and skips licensed', () async {
      final store = FileBibleStore(directoryOverride: tempDir, maxCachedChapters: 2);
      final api = FakeBibleApi();
      final repo = BibleRepository(store: store, api: api);
      await repo.init();

      await repo.getChapter('BSB', 'JHN', 1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await repo.getChapter('BSB', 'JHN', 2);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await repo.getChapter('BSB', 'JHN', 3);

      // JHN 1 should have been evicted from disk cache.
      final cacheFiles = Directory('${tempDir.path}/cache')
          .listSync(recursive: true)
          .whereType<File>()
          .toList();
      expect(cacheFiles.length, 2);

      // Licensed version is never written to disk cache.
      await repo.getChapter('LIC', 'JHN', 1);
      final licCache = await store.readCachedChapter('LIC', 'ed1', 'JHN', 1);
      expect(licCache, isNull);
    });

    test('download install, sha256 mismatch, resume, crash safety, update, and offline read', () async {
      final store = FileBibleStore(directoryOverride: tempDir);
      final badApi = FakeBibleApi(
        downloadShaOverride: '0000000000000000000000000000000000000000000000000000000000000000',
      );
      final badRepo = BibleRepository(store: store, api: badApi);
      await badRepo.init();
      final bsb = badRepo.catalog!.versionById('BSB')!;

      await badRepo.downloadVersion(bsb);
      expect(badRepo.downloadState('BSB').error, contains('checksum'));
      expect(badRepo.isInstalled('BSB'), isFalse);
      expect(await store.partFileSize('BSB'), 0);

      // Interrupted download → resume sends Range.
      final resumeApi = FakeBibleApi(failDownloadAfterBytes: 50);
      final resumeRepo = BibleRepository(store: store, api: resumeApi);
      await resumeRepo.init();
      await resumeRepo.downloadVersion(resumeRepo.catalog!.versionById('BSB')!);
      expect(resumeRepo.downloadState('BSB').canResume, isTrue);
      expect(await store.partFileSize('BSB'), 50);

      // Crash before installed.json = not installed.
      expect(await store.readInstalledInfo('BSB'), isNull);

      // Resume completes install.
      await resumeRepo.downloadVersion(resumeRepo.catalog!.versionById('BSB')!);
      expect(resumeApi.lastDownloadResumeFrom, 50);
      expect(resumeRepo.isInstalled('BSB'), isTrue);

      // Offline install still readable when network throws on every call.
      final offlineApi = FakeBibleApi(throwOnAllCalls: true);
      final offlineRepo = BibleRepository(store: store, api: offlineApi);
      await offlineRepo.init();
      final ch = await offlineRepo.getChapter('BSB', 'JHN', 1);
      expect(ch.verses[1], contains('Morning light shines'));

      // Failed update keeps old edition readable.
      final failUpdateApi = FakeBibleApi(
        downloadShaOverride: 'bad_sha',
      );
      final updateRepo = BibleRepository(store: store, api: failUpdateApi);
      await updateRepo.init();
      final newBsb = failUpdateApi.buildCatalog(bsbEdition: 'ed2').versionById('BSB')!;
      await updateRepo.downloadVersion(newBsb);
      expect(updateRepo.isInstalled('BSB'), isTrue);
      final stillReadable = await updateRepo.getChapter('BSB', 'JHN', 2);
      expect(stillReadable.edition, 'ed1');

      // Remove deletes files.
      await updateRepo.removeDownload('BSB');
      expect(updateRepo.isInstalled('BSB'), isFalse);
      expect(Directory('${tempDir.path}/offline/BSB').existsSync(), isFalse);
    });

    test('sign-out keeps offline/ and catalog.json; delete account wipes all', () async {
      final store = FileBibleStore(directoryOverride: tempDir);
      final api = FakeBibleApi();
      final repo = BibleRepository(store: store, api: api);
      await repo.init();
      await repo.downloadVersion(repo.catalog!.versionById('BSB')!);
      await store.writeAnnotations([
        const BibleAnnotation(
          id: '11111111-1111-4111-8111-111111111111',
          kind: BibleAnnotationKind.bookmark,
          book: 'JHN',
          chapter: 1,
          verseStart: 1,
          verseEnd: 1,
          versionId: 'BSB',
          updatedAt: 100,
        ),
      ]);

      await store.clearPersonalData();
      expect(File('${tempDir.path}/annotations.json').existsSync(), isFalse);
      expect(File('${tempDir.path}/catalog.json').existsSync(), isTrue);
      expect(File('${tempDir.path}/offline/BSB/installed.json').existsSync(), isTrue);

      await store.clearAllData();
      expect(tempDir.existsSync(), isFalse);
    });
  });

  group('Annotations sync & Share format', () {
    test('local-first outbox sync, last-write-wins merge, and tombstones', () async {
      final tempDir = await Directory.systemTemp.createTemp('bible_sync_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final store = FileBibleStore(directoryOverride: tempDir);
      final api = FakeBibleApi();
      // Seed a newer remote note and a tombstone.
      api.serverAnnotations.addAll([
        const BibleAnnotation(
          id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
          kind: BibleAnnotationKind.note,
          book: 'JHN',
          chapter: 1,
          verseStart: 1,
          verseEnd: 1,
          versionId: 'BSB',
          note: 'Server newer note',
          updatedAt: 5000,
        ),
      ]);

      final sync = BibleSyncController(store: store, api: api);
      await sync.init(syncAfterLoad: false);
      await sync.upsertHighlight(
        versionId: 'BSB',
        book: 'JHN',
        chapter: 1,
        verseStart: 2,
        verseEnd: 2,
        color: BibleHighlightColor.yellow,
      );
      expect(sync.annotations.length, 1);

      await sync.syncNow();
      expect(sync.annotations.length, 2);

      // Tombstone removes locally.
      final hlId = sync.annotations
          .firstWhere((a) => a.kind == BibleAnnotationKind.highlight)
          .id;
      await sync.deleteAnnotation(hlId);
      await sync.syncNow();
      expect(sync.annotations.any((a) => a.id == hlId), isFalse);
    });

    test('share text format for single, range, and non-contiguous verses', () {
      final ch = FakeBibleApi.sampleChapter('BSB', 'JHN', 3);
      final pdVersion = FakeBibleApi().buildCatalog().versionById('BSB')!;
      final licVersion = FakeBibleApi().buildCatalog().versionById('LIC')!;

      final single = formatBibleShareText(
        chapter: ch,
        version: pdVersion,
        bookName: 'John',
        verses: [1],
      );
      expect(
        single,
        '“Morning light shines on JHN chapter 3 verse one.”\n— John 3:1 (BSB)',
      );

      final range = formatBibleShareText(
        chapter: ch,
        version: pdVersion,
        bookName: 'John',
        verses: [1, 2],
      );
      expect(
        range,
        '“1 Morning light shines on JHN chapter 3 verse one. '
        '2 Peaceful waters flow beside the quiet path in BSB.”\n— John 3:1-2 (BSB)',
      );

      final nonContig = formatBibleShareText(
        chapter: ch,
        version: licVersion,
        bookName: 'John',
        verses: [1, 3],
      );
      expect(nonContig, contains('— John 3:1, 3 (LIC)'));
      expect(nonContig, contains('Sample Licensed Attribution.'));
    });
  });
}
