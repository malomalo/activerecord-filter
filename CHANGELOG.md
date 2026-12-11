# Changelog

## [Unreleased]

### Changed
- **Breaking:** `ActiveRecord::UnkownFilterError` is renamed
  `ActiveRecord::InvalidFilter` and now subclasses
  `ActiveRecord::StatementInvalid` instead of `NoMethodError`, matching
  activerecord-sort's `ActiveRecord::InvalidSort`. A
  `rescue ActiveRecord::StatementInvalid` handler now catches a bad filter;
  one rescuing `NoMethodError` no longer does. The old name is removed;
  rescue `ActiveRecord::InvalidFilter` instead.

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

### Breaking changes

This is a major release. Filters on collection associations (`has_many`,
`has_and_belongs_to_many`, `has_many :through`) changed from a join to a
semi-join:

- **No join for a collection filter.** Filtering on a collection no longer adds
  a `LEFT OUTER JOIN` for it. It matches with a semi-join instead, so it only
  narrows the parent rows and never multiplies them (see "Fixed"). The subquery
  reads the associated rows and selects the key that points back at the
  parent, without reading the parent table again
  (`accounts.id IN (SELECT photos.account_id FROM photos WHERE ...)`; for
  `has_and_belongs_to_many` and a single-step `has_many :through`, the target
  joined to the join or through table). SQL you wrote that relied on the
  filter's join no longer has the table to refer to: `.where('photos.id > 0')`,
  `.order('photos.id')` or `.select('photos.format')` after
  `.filter(photos: {...})` now raise `missing FROM-clause entry for table
  "photos"`. Add `.joins(:photos)` for those (next item). The generated SQL
  changed shape, so anything asserting on the exact SQL needs updating.
  `belongs_to` and `has_one` still join.
- **Your own join of the collection is filtered.** If the query joins the
  collection with `joins` or `left_outer_joins` (association names: symbols,
  hashes, arrays), before or after `filter`, the filter puts its conditions on
  that join instead of semi-joining, as before this release:
  `Account.joins(:photos).filter(photos: {format: 'jpg'})` is
  `INNER JOIN photos ON photos.account_id = accounts.id WHERE photos.format = 'jpg'`,
  so the joined rows you pluck, order or group by are narrowed too. The join is
  only used at the same nesting path as in the filter (`joins(photos:
  :comments)` for `filter(photos: {comments: ...})`), and a collection further
  down that isn't joined is semi-joined from the joined table
  (`photos.id IN (SELECT comments.photo_id FROM comments ...)`). With the join,
  `true`/`false`/`nil` test whether the joined row exists. `joins(:tags)` counts
  as joining a `has_and_belongs_to_many`'s join table. A join a `filter_on`
  declares with `joins:` counts as well. Not recognised: SQL string joins and
  Arel join nodes (the filter semi-joins), and `eager_load`/`includes` (the
  filter semi-joins, so the loaded associations keep all their rows; before
  this release the filter and the eager load each joined the association, the
  eager load under an alias such as `photos_accounts`, which multiplied the rows
  but didn't narrow the loaded records either).
- **Unsupported collection filters raise.** Where the subquery can't be built,
  the filter raises `ActiveRecord::UnkownFilterError` naming the association
  and the reason, instead of joining: a `has_many :through` of another
  `:through` or with `source_type:`, a `:through` whose target and through
  association use the same table or whose filter joins the through table a
  second time, an association scope or default scope that joins, eager loads or
  sets `from`, a filter inside the collection that uses a `filter_on` declared
  with `joins:`, and a composite key on the association. Joining the
  association in the query (previous item) avoids the error. Support in the
  subquery is planned (TODO). An association scope that takes the owner as an
  argument still raises Rails' `ArgumentError`.
- **Composite-key owners:** a condition on a collection of a model with a
  composite primary key still joins. Presence (`true`/`false`/`nil`) without a
  counter cache now raises `ActiveRecord::UnkownFilterError`. Before this
  release `true`/`false` on a `has_many` raised `RuntimeError: Not Supported`
  and the other cases generated invalid SQL (`missing FROM-clause entry`).
  Tracked in
  [#39](https://github.com/malomalo/activerecord-filter/issues/39).
- **Each collection filter is its own condition.** Previously, every filter on
  the same association shared one join, so they all had to hold on the same
  associated row: `filter(photos: {format: 'jpg'}).filter(photos: {format:
  'png'})` could never match. It now matches parents that have both. Only the
  conditions inside one association's value (the keys of its hash, or the
  elements of its array) are still tested against the same associated row;
  repeating the association in another key (`photo_ids:`), in another `filter`
  call, or in a top-level `AND`/`OR` array makes a separate condition. (With
  your own join of the association, they all go on that join, as before.)
- **`NULL` conditions match existing rows only.** A condition that is true of
  `NULL` (`photos: {format: nil}`, `regions_regions: {parent_id: 42, kind:
  nil}`) now matches a row that exists with that value. It used to also match
  parents with no associated rows at all, because they joined as one all-`NULL`
  row.
- **`photo_ids: nil` and `photos: {id: nil}` (or `id: false`) match nothing**,
  as every associated row has an id. They used to return parents with no
  photos through the join's all-`NULL` row. Use `photos: false` or
  `photos: nil` for "has no photos".
- **Sorting with activerecord-sort.** A collection filter combined with a
  relation sort from
  [activerecord-sort](https://github.com/malomalo/activerecord-sort) ranks each
  parent by all of its associated rows, not just the ones the filter matched,
  because the sort's join is outside the filter's subquery. This needs an
  activerecord-sort that includes malomalo/activerecord-sort#25, which keeps
  the sort's join out of `left_outer_joins_values`. With an older
  activerecord-sort, the filter sees the sort's `left_outer_joins` as your own
  join and filters on it, so the sort only sees the matching rows, as before
  this release.

Models on a [Sunstone](https://github.com/malomalo/sunstone) connection
(`Model.sunstone?`) are not affected: their collection filters build the same
joins and predicates as before, which Sunstone turns into a nested filter for
its remote API, and none of the cases above raise for them.

### Changed
- JSON path predicates now render as `#> array['key']` instead of
  `#>'{key}'` (the arel-extensions fix above). PostgreSQL const-folds the array
  back to `'{key}'::text[]`, so expression indexes written against the literal
  form still match.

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
  WHERE regions_regions.parent_id = 42)`, and nesting it
  (`parents: {regions_regions: {parent_id: 42}}`) filters the nested
  association's own join rows. The semi-join changes in this release had also
  broken it with `missing FROM-clause entry` when the join table has the name
  Rails gives the `has_and_belongs_to_many`'s hidden `has_many`, which is the
  case for a default join table between un-namespaced models
  (`Building.filter(addresses_buildings: {address_id: 1})`).
- A collection association declared on an abstract class and inherited
  (`has_many :notes, as: :notable` on an abstract base) can be filtered; the
  subquery and the `as:` type come from the model being filtered.
- A polymorphic `belongs_to` nested under another joined association
  (`Comment.filter(photo: {imageable: {as: 'User', ...}})`, or under a
  collection the query joins) raised `ActiveRecord::ConfigurationError`. This
  applies to Sunstone models too.

Not fixed by this change:
- A `filter_on` declared with `joins: :photos` (or any association) at the top
  level still joins it, so it can still multiply rows.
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
