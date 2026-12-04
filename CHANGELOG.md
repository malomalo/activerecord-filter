# Changelog

## [Unreleased]

### Added
- Filtering on PostgreSQL range columns (`int4range`, `int8range`, `numrange`,
  `tsrange`, `tstzrange`, `daterange`) with the `contains` (`@>`), `overlaps`
  (`&&`), `not_overlaps`, `contained_by` (`<@`), `eq`, `neq` and the positional
  `ends_before` (`<<`), `starts_after` (`>>`), `ends_by`
  (`&<`), `starts_by` (`&>`) and `adjacent_to` (`-|-`) operators. The
  operand is either a single point or a range — a Ruby Range, or a Hash naming
  its bounds, where inclusivity is part of the key: `{begin:, end:}` is `[a,b]`,
  `{begin:, end_before:}` is `[a,b)`, `{begin_after:, end:}` is `(a,b]` and
  `{begin_after:, end_before:}` is `(a,b)`. An omitted bound is unbounded, and
  each bound key also accepts its plural (`begins`, `ends`, ...). See
  the README for the full syntax.
- Opt-in relative date/time filtering on `date`/`datetime`/`time`/`timestamp`
  columns, and on range columns over them (`tsrange`, `tstzrange`,
  `daterange`), where a point or either bound may be relative. Enabled with
  `ActiveRecord::Filter::RelativeTime.enable!` from an initializer. Values may be the keyword `now`, or a Hash with an `at` anchor
  plus any of the `add`, `subtract`, `start_of` and `end_of` operations — e.g.
  `filter(created_at: {gt: {at: 'now', subtract: '1 month', start_of: 'month'}})`.
  Until `enable!` is called nothing is resolved and filtering is unchanged. See
  the README for the full syntax.

### Security
- Require `arel-extensions` >= 9.0.1, which fixes a SQL injection in JSON path
  handling (GHSA-75hc-9q9v-9cv2). A filter key such as `"metadata.subkey"` was
  interpolated into the `#>'{...}'` array literal unescaped, so an
  attacker-controlled key could break out of the path and inject SQL.

### Changed
- JSON path predicates now render as `#> array['key']` instead of
  `#>'{key}'` (the arel-extensions fix above). PostgreSQL const-folds the array
  back to `'{key}'::text[]`, so expression indexes written against the literal
  form still match.

- Filtering on a collection association (`has_many`, `has_and_belongs_to_many`,
  `has_many :through`) now matches with a semi-join
  (`parent.id IN (SELECT parent.id ... WHERE ...)`) instead of `LEFT OUTER JOIN`s,
  so it only narrows the parent rows and never multiplies them. See "Fixed".
  `belongs_to` and `has_one` still join.
- Each `filter` call on a collection association is now an independent "has a
  matching row" condition. Previously, repeated filters on the same association
  shared one join, so they had to hold on the same associated row —
  `filter(photos: {format: 'jpg'}).filter(photos: {format: 'png'})` could never
  match. It now matches parents that have both. Conditions inside a single
  `filter` call (the keys of one hash, or the elements of one array) are still
  tested against the same associated row.
- The generated SQL for collection filters changed shape (a subquery rather
  than joins), so anything asserting on the exact SQL will need updating.

### Fixed
- A filter on a collection association returned the parent once per matching
  associated row, which broke lists, pagination and counts; `.distinct` fixed
  lists but `COUNT(*)` was still wrong. It now returns each parent once.
- `nil`/`false`/`true` on a `has_and_belongs_to_many` association generated
  invalid SQL (`missing FROM-clause entry`), and `nil` on a `has_many` did the
  same. `has_many` and `has_many :through` presence filters also raised
  `Not Supported` when there was no counter cache column. All collection
  associations now support them: `true` means "has at least one", and
  `false`/`nil` means "has none". A counter cache is still used when present.

### Known issues
- Filtering directly on a `has_and_belongs_to_many` join table
  (`regions_regions: {parent_id: 42}`) still uses a `LEFT OUTER JOIN` and can
  still return a parent once per matching row. Filter through the association
  instead. Not yet fixed.
- Combining a collection filter with a relation sort from activerecord-sort has
  not been tested against this change. activerecord-sort#24 (open) is the sort-side
  companion, making `.distinct` work after a relation sort.

### CI
- Raise `max_connections` to 500 on the Postgres and MySQL jobs. The ActiveRecord
  suite can exhaust the 100-slot PGDG default depending on the minitest seed,
  cascading into hundreds of "too many clients already" errors unrelated to the
  gem. Ported from malomalo/arel-extensions#13.

## [9.0.0] - 2026-08-27

### Changed
- Switched to independent Semantic Versioning. Prior releases tracked the Rails
  major/minor line; the version number no longer maps to a Rails version.
- Require Ruby >= 3.3.
- Require ActiveRecord >= 8.0 (dropped support for Rails older than 8.0).

### Added
- Gemspec `metadata` (source code, changelog, MFA-required).

### CI
- Modernized the workflow: test the Rails 8.0 and 8.1 series (resolving the
  latest patch release automatically), scope triggers to `master` with a
  cancel-in-progress concurrency group, replace the deprecated `apt-key` with a
  keyring, run MySQL as a service container, guard the sed/injection steps so a
  silent no-op fails the build, and bump `actions/checkout` to v7.

### Packaging
- Removed the deprecated `test_files` gemspec declaration.

### Documentation
- Expanded the README: AND/OR grouping, filtering across associations
  (including polymorphic), and the supported column-type predicates.

## Earlier releases

Prior versions tracked the matching Rails release. See the Git history and
RubyGems for details:

- [8.1.0] - 2026-01-06
- [8.0.0] - 2025-01-28
- [7.0.1] - 2024-09-09
- [7.0.0] - 2022-12-07
- [6.1.0] - 2021-01-14
- [6.0.0.7] - 2020-06-26

[9.0.0]: https://rubygems.org/gems/activerecord-filter/versions/9.0.0
[8.1.0]: https://rubygems.org/gems/activerecord-filter/versions/8.1.0
[8.0.0]: https://rubygems.org/gems/activerecord-filter/versions/8.0.0
[7.0.1]: https://rubygems.org/gems/activerecord-filter/versions/7.0.1
[7.0.0]: https://rubygems.org/gems/activerecord-filter/versions/7.0.0
[6.1.0]: https://github.com/malomalo/activerecord-filter/releases/tag/v6.1.0
[6.0.0.7]: https://github.com/malomalo/activerecord-filter/releases/tag/v6.0.0.7
