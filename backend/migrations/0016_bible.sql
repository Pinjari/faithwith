CREATE TABLE bible_versions (
  id TEXT PRIMARY KEY,
  abbreviation TEXT NOT NULL,
  name TEXT NOT NULL,
  language TEXT NOT NULL,
  direction TEXT NOT NULL DEFAULT 'ltr' CHECK (direction IN ('ltr', 'rtl')),
  edition TEXT NOT NULL,
  license_kind TEXT NOT NULL CHECK (license_kind IN ('public_domain', 'cc_by', 'cc_by_sa', 'licensed')),
  license_attribution TEXT NOT NULL,
  license_url TEXT,
  offline_allowed INTEGER NOT NULL CHECK (offline_allowed IN (0, 1)),
  bundle_key TEXT,
  bundle_bytes INTEGER,
  bundle_sha256 TEXT,
  enabled INTEGER NOT NULL DEFAULT 0 CHECK (enabled IN (0, 1)),
  sort_order INTEGER NOT NULL DEFAULT 100,
  updated_at INTEGER NOT NULL
);

CREATE TABLE bible_books (
  version_id TEXT NOT NULL REFERENCES bible_versions(id) ON DELETE CASCADE,
  book_id TEXT NOT NULL,
  name TEXT NOT NULL,
  short_name TEXT NOT NULL,
  testament TEXT NOT NULL CHECK (testament IN ('OT', 'NT')),
  chapters INTEGER NOT NULL CHECK (chapters BETWEEN 1 AND 150),
  aliases_json TEXT NOT NULL DEFAULT '[]',
  sort_order INTEGER NOT NULL,
  PRIMARY KEY (version_id, book_id)
);
CREATE INDEX idx_bible_books_order ON bible_books(version_id, sort_order);

CREATE TABLE bible_chapters (
  version_id TEXT NOT NULL,
  book_id TEXT NOT NULL,
  chapter INTEGER NOT NULL CHECK (chapter BETWEEN 1 AND 150),
  edition TEXT NOT NULL,
  json TEXT NOT NULL,
  PRIMARY KEY (version_id, book_id, chapter),
  FOREIGN KEY (version_id, book_id) REFERENCES bible_books(version_id, book_id) ON DELETE CASCADE
);

-- D1 wrangler d1 export cannot export virtual tables. Re-run the content import to restore FTS.
CREATE VIRTUAL TABLE bible_fts USING fts5(
  text, version_id UNINDEXED, book_id UNINDEXED, chapter UNINDEXED, verse UNINDEXED,
  book_order UNINDEXED, tokenize = 'unicode61 remove_diacritics 2'
);

CREATE TABLE bible_annotations (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('highlight', 'bookmark', 'note')),
  book_id TEXT NOT NULL,
  chapter INTEGER NOT NULL CHECK (chapter BETWEEN 1 AND 150),
  verse_start INTEGER NOT NULL CHECK (verse_start >= 1),
  verse_end INTEGER NOT NULL CHECK (verse_end >= verse_start),
  version_id TEXT NOT NULL,
  color TEXT CHECK (color IS NULL OR color IN ('yellow', 'green', 'blue', 'pink', 'purple')),
  note TEXT CHECK (note IS NULL OR length(note) <= 2000),
  updated_at INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
  server_updated_at INTEGER NOT NULL
);
CREATE INDEX idx_bible_annotations_sync ON bible_annotations(user_id, server_updated_at);
CREATE INDEX idx_bible_annotations_live ON bible_annotations(user_id, deleted);
CREATE INDEX idx_bible_annotations_purge ON bible_annotations(server_updated_at) WHERE deleted = 1;

CREATE TABLE bible_reading_state (
  user_id TEXT PRIMARY KEY NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  last_read_json TEXT,
  settings_json TEXT CHECK (settings_json IS NULL OR length(settings_json) <= 4096),
  updated_at INTEGER NOT NULL
);

CREATE TABLE bible_history (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  version_id TEXT NOT NULL,
  book_id TEXT NOT NULL,
  chapter INTEGER NOT NULL CHECK (chapter BETWEEN 1 AND 150),
  read_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, version_id, book_id, chapter)
);
CREATE INDEX idx_bible_history_recent ON bible_history(user_id, read_at DESC);

CREATE TABLE bible_plan_progress (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  plan_id TEXT NOT NULL,
  started_on TEXT NOT NULL,
  completed_days_json TEXT NOT NULL DEFAULT '[]',
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, plan_id)
);

CREATE TABLE bible_downloads (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  day TEXT NOT NULL,
  version_id TEXT NOT NULL,
  PRIMARY KEY (user_id, day, version_id)
);
