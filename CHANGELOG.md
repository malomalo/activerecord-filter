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
- **Breaking:** filtering on a collection association (`has_many`,
  `has_and_belongs_to_many`, `has_many :through`) no longer adds a `LEFT OUTER
  JOIN` for the association to the query. It matches with a semi-join instead,
  so it only narrows the parent rows and never multiplies them. See "Fixed".
  The subquery reads the associated rows and selects the key that points back
  at the parent, without reading the parent table again
  (`accounts.id IN (SELECT photos.account_id FROM photos WHERE ...)`; for
  `has_and_belongs_to_many` and a single-step `has_many :through`, the target
  joined to the join or through table). A `has_many :through` of another
  `:through`, one with `source_type:`, an association scope that takes the
  owner as an argument, a composite key, an association scope that joins or
  eager loads, a `:through` whose filter joins the through table a second
  time, and a filter that uses a `filter_on` with `joins:` use
  `parent.id IN (SELECT parent.id FROM parent LEFT OUTER JOIN ... WHERE ...)`
  instead. Both forms match the same rows. Two consequences:
  - SQL you wrote that relied on that join no longer has the table to refer to,
    e.g. `.filter(photos: {...}).where('photos.id > 0')`, `.order('photos.id')`
    or `.select('photos.format')` now raise `missing FROM-clause entry for table
    "photos"`. Add the join yourself (`.joins(:photos)`) for those.
  - The generated SQL changed shape, so anything asserting on the exact SQL will
    need updating.

  `belongs_to` and `has_one` still join.
- Each association filter on a collection is now its own "has a matching row"
  condition. Previously, every filter on the same association shared one join, so
  they all had to hold on the same associated row —
  `filter(photos: {format: 'jpg'}).filter(photos: {format: 'png'})` could never
  match. It now matches parents that have both. Only the conditions inside one
  association's value (the keys of its hash, or the elements of its array) are
  still tested against the same associated row; repeating the association in
  another key (`photo_ids:`), in another `filter` call, or in a top-level
  `AND`/`OR` array makes a separate condition.
- A condition that is true of `NULL` (`photos: {format: nil}`) on a collection
  now matches a row that exists with that value. It used to also match parents
  with no associated rows at all, because they join as one all-`NULL` row.
- A collection filter combined with a relation sort from
  [activerecord-sort](https://github.com/malomalo/activerecord-sort) sorts over
  all of the parent's associated rows, not just the ones the filter matched,
  because the sort's join is outside the filter's subquery. Previously the two
  shared a join, so an aggregate sort only saw the matching rows.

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
  "Has none" is written `NOT EXISTS` rather than `NOT IN`, which PostgreSQL does
  not plan as an anti-join and which is quadratic on large tables.
- Nesting through a self-referential `has_and_belongs_to_many`
  (`parents: {parents: {...}}`, `parents: {parents: false}`) generated invalid SQL.

- Filtering directly on a `has_and_belongs_to_many` join table
  (`regions_regions: {parent_id: 42}`) returned the parent once per matching
  join row. It is now semi-joined like the association, reading only the join
  table: `regions.id IN (SELECT regions_regions.child_id FROM regions_regions
  WHERE regions_regions.parent_id = 42)`. As with other collection filters, a
  condition true of `NULL` (`{parent_id: 42, kind: nil}`) now matches only an
  existing join row with that value, not a parent with no join rows, and
  nesting it (`parents: {regions_regions: {parent_id: 42}}`) now filters the
  nested association's own join rows. The semi-join changes in this release had
  also broken it with `missing FROM-clause entry` when the join table has the
  name Rails gives the `has_and_belongs_to_many`'s hidden `has_many`, which is
  the case for a default join table between un-namespaced models
  (`Building.filter(addresses_buildings: {address_id: 1})`).

Not fixed by this change:
- A `filter_on` declared with `joins: :photos` (or any association) still joins
  it, so it can still multiply rows. An owner with a composite primary key
  falls back to the join too, as the subquery selects a single key.
- Combining a collection filter with a relation sort has not been run against the
  real activerecord-sort. activerecord-sort#24 (open) is the sort-side
  companion, making `.distinct` work after a relation sort; the combination was
  only checked from the generated SQL.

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
