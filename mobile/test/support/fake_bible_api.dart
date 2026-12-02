import 'dart:convert';
import 'dart:io';

import 'package:christian_companion_app/core/bible/bible_models.dart';
import 'package:christian_companion_app/core/worker_api.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

class FakeBibleApi extends WorkerApi {
  FakeBibleApi({
    this.featureDisabled = false,
    this.throwOnAllCalls = false,
    this.downloadBytesOverride,
    this.downloadShaOverride,
    this.failDownloadAfterBytes,
  }) : super(Dio(), () async => 'fake-token');

  bool featureDisabled;
  bool throwOnAllCalls;
  List<int>? downloadBytesOverride;
  String? downloadShaOverride;
  int? failDownloadAfterBytes;

  int chapterRequests = 0;
  int? lastDownloadResumeFrom;
  final List<BibleAnnotation> serverAnnotations = [];
  BibleReadingState serverState = const BibleReadingState();
  final List<BiblePlanProgress> serverPlanProgress = [];

  static const List<BibleBook> sampleBooks = [
    BibleBook(
      id: 'MAL',
      name: 'Malachi',
      shortName: 'Mal',
      testament: 'OT',
      chapters: 4,
      aliases: ['Ml'],
    ),
    BibleBook(
      id: 'MAT',
      name: 'Matthew',
      shortName: 'Matt',
      testament: 'NT',
      chapters: 2,
      aliases: ['Mat', 'Mt'],
    ),
    BibleBook(
      id: 'JHN',
      name: 'John',
      shortName: 'John',
      testament: 'NT',
      chapters: 3,
      aliases: ['Jhn', 'Jn'],
    ),
  ];

  late final List<int> validBsbBundleBytes = _buildBundleBytes('BSB', 'ed1');
  late final String validBsbBundleSha =
      sha256.convert(validBsbBundleBytes).toString();

  static List<int> _buildBundleBytes(String versionId, String edition) {
    final bundle = {
      'version': versionId,
      'edition': edition,
      'books': [
        for (final b in sampleBooks)
          {
            'id': b.id,
            'name': b.name,
            'chapters': [
              for (var c = 1; c <= b.chapters; c++)
                sampleChapter(versionId, b.id, c, edition: edition).toJson(),
            ],
          },
      ],
    };
    return GZipCodec().encode(utf8.encode(jsonEncode(bundle)));
  }

  BibleVersionsCatalog buildCatalog({String bsbEdition = 'ed1'}) {
    final bundleBytes = bsbEdition == 'ed1'
        ? validBsbBundleBytes
        : _buildBundleBytes('BSB', bsbEdition);
    final bundleSha = downloadShaOverride ??
        sha256.convert(bundleBytes).toString();
    return BibleVersionsCatalog(
      defaultVersionId: 'BSB',
      defaultsByLanguage: const {'en': 'BSB'},
      versions: [
        BibleVersion(
          id: 'BSB',
          abbreviation: 'BSB',
          name: 'Sample Standard Version',
          language: 'en',
          direction: 'ltr',
          edition: bsbEdition,
          license: const BibleLicense(
            kind: 'public_domain',
            attribution: 'Sample Public Domain Text.',
          ),
          offline: BibleOffline(
            allowed: true,
            bytes: bundleBytes.length,
            sha256: bundleSha,
          ),
          books: sampleBooks,
        ),
        const BibleVersion(
          id: 'LIC',
          abbreviation: 'LIC',
          name: 'Sample Licensed Version',
          language: 'en',
          direction: 'ltr',
          edition: 'ed1',
          license: BibleLicense(
            kind: 'licensed',
            attribution: 'Sample Licensed Attribution.',
            url: 'https://example.com/license',
          ),
          offline: BibleOffline(allowed: false),
          books: sampleBooks,
        ),
      ],
    );
  }

  static BibleChapter sampleChapter(
    String versionId,
    String book,
    int chapter, {
    String edition = 'ed1',
  }) {
    final bookMeta = sampleBooks.firstWhere(
      (b) => b.id == book,
      orElse: () => sampleBooks.first,
    );
    return BibleChapter(
      version: versionId,
      edition: edition,
      book: book,
      bookName: bookMeta.name,
      chapter: chapter,
      blocks: [
        BibleBlock.heading('Sample Heading $book $chapter'),
        BibleBlock.paragraph([
          BibleVerseItem(
            v: 1,
            text: 'Morning light shines on $book chapter $chapter verse one.',
          ),
          BibleVerseItem(
            v: 2,
            text: 'Peaceful waters flow beside the quiet path in $versionId.',
            wj: const [BibleWjRange(0, 15)],
          ),
        ]),
        BibleBlock.poetry(
          indent: 1,
          items: [
            BibleVerseItem(
              v: 3,
              text: 'Walk gently in hope and kindness today.',
            ),
            BibleVerseItem(
              v: 3,
              text: 'Carry light into every quiet room.',
              cont: true,
            ),
          ],
        ),
      ],
      verses: {
        1: 'Morning light shines on $book chapter $chapter verse one.',
        2: 'Peaceful waters flow beside the quiet path in $versionId.',
        3: 'Walk gently in hope and kindness today. Carry light into every quiet room.',
      },
      attribution: versionId == 'LIC'
          ? 'Sample Licensed Attribution.'
          : 'Sample Public Domain Text.',
      etag: '"$edition"',
    );
  }

  @override
  Future<BibleVersionsCatalog> bibleVersions() async {
    if (throwOnAllCalls) throw Exception('Network offline');
    if (featureDisabled) throw const BibleFeatureDisabledException();
    return buildCatalog();
  }

  @override
  Future<BibleChapter?> bibleChapter(
    String versionId,
    String book,
    int chapter, {
    String? etag,
  }) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    chapterRequests++;
    final ch = sampleChapter(versionId, book, chapter);
    if (etag != null && etag == ch.etag) return null;
    return ch;
  }

  @override
  Future<BibleSearchPage> bibleSearch(
    String version,
    String query, {
    String scope = 'all',
    int limit = 25,
    String? cursor,
  }) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    return BibleSearchPage(
      query: query,
      reference: query.toLowerCase().contains('john 3:16') ||
              query.toLowerCase().contains('jhn 3')
          ? const BibleRef(book: 'JHN', chapter: 3, verse: 1)
          : null,
      results: [
        BibleSearchHit(
          book: 'JHN',
          chapter: 1,
          verse: 1,
          text: 'Morning light shines on JHN chapter 1 verse one.',
          snippet: 'Morning [light] shines on JHN chapter 1 verse one.',
        ),
      ],
      nextCursor: null,
    );
  }

  @override
  Future<void> bibleDownload(
    String versionId,
    File target, {
    int resumeFrom = 0,
    CancelToken? cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    lastDownloadResumeFrom = resumeFrom;
    final data = downloadBytesOverride ?? validBsbBundleBytes;
    if (!target.parent.existsSync()) target.parent.createSync(recursive: true);
    final slice = resumeFrom > 0 && resumeFrom < data.length
        ? data.sublist(resumeFrom)
        : data;
    if (failDownloadAfterBytes != null && resumeFrom == 0) {
      await target.writeAsBytes(
        data.sublist(0, failDownloadAfterBytes!),
        flush: true,
      );
      throw DioException(
        requestOptions: RequestOptions(path: '/v1/bible/$versionId/download'),
        type: DioExceptionType.connectionError,
      );
    }
    await target.writeAsBytes(
      slice,
      mode: resumeFrom > 0 ? FileMode.append : FileMode.write,
      flush: true,
    );
    onProgress?.call(data.length, data.length);
  }

  @override
  Future<({List<BibleAnnotation> items, int serverTime})> bibleAnnotations({
    int since = 0,
  }) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    final filtered =
        serverAnnotations.where((a) => a.updatedAt > since).toList();
    final maxT = filtered.fold<int>(
      since,
      (prev, e) => e.updatedAt > prev ? e.updatedAt : prev,
    );
    return (items: filtered, serverTime: maxT);
  }

  @override
  Future<({List<BibleAnnotation> items, int serverTime})> syncBibleAnnotations(
    List<BibleAnnotation> items,
  ) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    for (final item in items) {
      final idx = serverAnnotations.indexWhere((a) => a.id == item.id);
      if (idx < 0 || item.updatedAt > serverAnnotations[idx].updatedAt) {
        if (idx >= 0) {
          serverAnnotations[idx] = item;
        } else {
          serverAnnotations.add(item);
        }
      }
    }
    final maxT = serverAnnotations.fold<int>(
      0,
      (prev, e) => e.updatedAt > prev ? e.updatedAt : prev,
    );
    return (items: List<BibleAnnotation>.from(serverAnnotations), serverTime: maxT);
  }

  @override
  Future<BibleReadingState> bibleState() async {
    if (throwOnAllCalls) throw Exception('Network offline');
    return serverState;
  }

  @override
  Future<void> saveBibleState(BibleReadingState state) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    serverState = state;
  }

  @override
  Future<void> addBibleHistory(String versionId, String book, int chapter) async {
    if (throwOnAllCalls) throw Exception('Network offline');
  }

  @override
  Future<List<BiblePlan>> biblePlans() async {
    if (throwOnAllCalls) throw Exception('Network offline');
    return const [
      BiblePlan(
        id: 'john-3',
        title: 'Gospel of John in 3 days',
        days: 3,
        description: 'Read one chapter of John each day.',
        readings: [
          [BibleChapterRef(book: 'JHN', chapter: 1)],
          [BibleChapterRef(book: 'JHN', chapter: 2)],
          [BibleChapterRef(book: 'JHN', chapter: 3)],
        ],
      ),
    ];
  }

  @override
  Future<List<BiblePlanProgress>> biblePlanProgress() async {
    if (throwOnAllCalls) throw Exception('Network offline');
    return serverPlanProgress;
  }

  @override
  Future<void> saveBiblePlanProgress(BiblePlanProgress progress) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    serverPlanProgress.removeWhere((p) => p.planId == progress.planId);
    serverPlanProgress.add(progress);
  }

  @override
  Future<void> deleteBiblePlanProgress(String planId) async {
    if (throwOnAllCalls) throw Exception('Network offline');
    serverPlanProgress.removeWhere((p) => p.planId == planId);
  }
}
