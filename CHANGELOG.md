# Changelog

## 0.2.0 — 2026-12-01

### Added
- Export to Excel (⇧⌘E or the toolbar button). Pick the file name and folder, export the whole document or the selected array, and choose between keeping nested objects as JSON text or turning them into their own columns. The sheet has a bold, frozen header row with filters. Long numbers such as IDs are kept as text so no digits are lost.
- Update check: Loupe looks for a newer release on GitHub at most once a day and offers to download it. *Loupe → Check for Updates…* checks right away, and automatic checks can be turned off in the same menu.

### Changed
- Copy Value copies strings without their surrounding quotes and with escapes like `\n` and `\u00e7` decoded. Copy Key decodes escapes too.

## 0.1.1 — 2026-10-22

### Fixed
- Long values no longer wrap onto a second line and overlap the next row. They stay on one line and end with "…".

### Added
- Hover over a long value to see it in full.

## 0.1.0 — 2026-10-22

First public release.

- Opens JSON, NDJSON and JSON Lines files of any size with a lazy, one-level scanner
- 32-byte records per node instead of a document tree; arrays over 10,000 items are grouped into ranges
- Background full-text search with match highlighting and jump-to-match
- Light and dark themes, adjustable text size
- Copy value, key or JSONPath
- Tolerant of malformed input (single quotes, unquoted keys, trailing commas, truncated files)
- Universal binary for Apple silicon and Intel
