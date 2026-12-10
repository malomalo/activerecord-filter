# ActiveRecord::Filter

`ActiveRecord::Filter` provides an easy way to accept user input and filter a query by that input.

## Requirements

- Ruby >= 3.3
- ActiveRecord >= 8.0

## Installation

- Add `gem 'activerecord-filter', require: 'active_record/filter'`
- Run `bundle install`

Examples
--------

Normal columns:

```ruby
Property.filter(id: 5).to_sql
Property.filter(id: {eq: 5}).to_sql
Property.filter(id: {equal_to: 5}).to_sql
# => "... WHERE properties.id = 5 ..."

Property.filter(id: {not: 5}).to_sql
Property.filter(id: {neq: 5}).to_sql
Property.filter(id: {not_equal: 5}).to_sql
# => "... WHERE properties.id != 5 ..."

Property.filter(id: [5, 10, 15]).to_sql
# => "... WHERE properties.id IN (5, 10, 15) ..."

Property.filter(id: {in: [5, 10, 15]}).to_sql
# => "... WHERE properties.id IN (5, 10, 15) ..."

Property.filter(id: {not_in: [5, 10, 15]}).to_sql
# => "... WHERE properties.id NOT IN (5, 10, 15) ..."

Property.filter(id: {gt: 5}).to_sql
Property.filter(id: {greater_than: 5}).to_sql
# => "... WHERE properties.id > 5 ..."

Property.filter(id: {gte: 5}).to_sql
Property.filter(id: {gteq: 5}).to_sql
Property.filter(id: {greater_than_or_equal_to: 5}).to_sql
# => "... WHERE properties.id >= 5 ..."

Property.filter(id: {lt: 5}).to_sql
Property.filter(id: {less_than: 5}).to_sql
# => "... WHERE properties.id < 5 ..."

Property.filter(id: {lte: 5}).to_sql
Property.filter(id: {lteq: 5}).to_sql
Property.filter(id: {less_than_or_equal_to: 5}).to_sql
# => "... WHERE properties.id <= 5 ..."

Property.filter(address_id: nil).to_sql
# => "... WHERE properties.address_id IS NULL ..."

Property.filter(address_id: false).to_sql
# => "... WHERE properties.address_id IS NULL ..."

Property.filter(boolean_column: false).to_sql
# => "... WHERE properties.boolean_column = FALSE ..."

Property.filter(address_id: true).to_sql
# => "... WHERE properties.address_id IS NOT NULL ..."

Property.filter(boolean_column: true).to_sql
# => "... WHERE properties.boolean_column = TRUE ..."
```

String columns:

```ruby
Property.filter(name: {like: 'nam%'}).to_sql
# => "... WHERE properties.name LIKE 'nam%' ..."

Property.filter(name: {ilike: 'nam%'}).to_sql
# => "... WHERE properties.name ILIKE 'nam%' ..."

Property.filter(name: {ts_match: 'name'}).to_sql
# => "... WHERE to_tsvector("properties"."name") @@ to_tsquery('name') ..."
```

It can also work with array columns:

```ruby
Property.filter(tags: 'Skyscraper').to_sql
# => "...WHERE properties.tags = '{'Skyscraper'}'..."

Property.filter(tags: ['Skyscraper', 'Brick']).to_sql
# => "...WHERE properties.tags = '{"Skyscraper", "Brick"}'..."

Property.filter(tags: {overlaps: ['Skyscraper', 'Brick']}).to_sql
# => "...WHERE properties.tags && '{"Skyscraper", "Brick"}'..."

Property.filter(tags: {contains: ['Skyscraper', 'Brick']}).to_sql
# => "...WHERE accounts.tags @> '{"Skyscraper", "Brick"}'..."

Property.filter(tags: {excludes: ['Skyscraper', 'Brick']}).to_sql
# => "...WHERE NOT (accounts.tags @> '{"Skyscraper", "Brick"}')..."

Property.filter(tags: {contained_by: ['Skyscraper', 'Brick']}).to_sql
# => "...WHERE accounts.tags <@ '{"Skyscraper", "Brick"}'..."
```

And JSON columns:

```ruby
Property.filter(metadata: { eq: { key: 'value' } }).to_sql
# => "...WHERE "properties"."metadata" = '{\"key\":\"value\"}'..."

Property.filter(metadata: { contains: { key: 'value' } }).to_sql
# => "...WHERE "properties"."metadata" @> '{\"key\":\"value\"}'..."

Property.filter(metadata: { has_key: 'key' }).to_sql
# => "...WHERE "properties"."metadata" ? 'key'..."

Property.filter(metadata: { has_keys: ['key1', 'key2'] }).to_sql
# => "...WHERE "properties"."metadata" ?& array['key1', 'key2']..."

Property.filter(metadata: { has_any_key: ['key1', 'key2'] }).to_sql
# => "...WHERE "properties"."metadata" ?| array['key1', 'key2']..."

Property.filter("metadata.key": { eq: 'value' }).to_sql
# => "...WHERE "properties"."metadata" #> array['key'] = 'value'..."
```

Range columns
-------------

PostgreSQL range columns (`int4range`, `int8range`, `numrange`, `tsrange`,
`tstzrange`, `daterange`) can be filtered with operators that mirror
Ruby/PostgreSQL range semantics. Given a `career_period` range on `Player`:

```ruby
# @> — does the range contain this instant?
Player.filter(career_period: {contains: '2026-06-15'}).to_sql
# => "... WHERE players.career_period @> CAST('2026-06-15' AS timestamp) ..."

# @> — does the range contain this whole range?
Player.filter(career_period: {contains: {begin: '2026-01-01', end: '2026-12-31'}}).to_sql
# => "... WHERE players.career_period @> '[2026-01-01 00:00:00,2026-12-31 00:00:00]' ..."

# && — do the two ranges overlap?
Player.filter(career_period: {overlaps: {begin: '2026-01-01', end_before: '2026-06-30'}}).to_sql
# => "... WHERE players.career_period && '[2026-01-01 00:00:00,2026-06-30 00:00:00)' ..."

# <@ — is the range contained by this one?
Player.filter(career_period: {contained_by: {begin: '2000-01-01', end: '2030-01-01'}}).to_sql
# => "... WHERE players.career_period <@ '[2000-01-01 00:00:00,2030-01-01 00:00:00]' ..."
```

| Operator | SQL | Operand |
| --- | --- | --- |
| `contains` | `@>` | a single point, or a range |
| `overlaps` | `&&` | a range |
| `not_overlaps` | `NOT (… && …)` | a range |
| `contained_by` | `<@` | a range |
| `eq` | `=` | a range |
| `neq` / `not` / `not_equal` | `!=` | a range |
| `ends_before` | `<<` | a range |
| `starts_after` | `>>` | a range |
| `ends_by` | `&<` | a range |
| `starts_by` | `&>` | a range |
| `adjacent_to` | `-|-` | a range |

A **point** is a single value. It is cast to the range's element type, which is
what PostgreSQL requires on the right of `@>`.

A **range** is either a Ruby Range or a Hash naming its bounds. Whether a bound
is inclusive is part of the key: `begin`/`end` include it, `begin_after`/
`end_before` exclude it. That covers all four of PostgreSQL's combinations,
including the two a Ruby Range cannot express:

| Filter value | PostgreSQL | Matches |
| --- | --- | --- |
| `1..3` | `[1,3]` | 1, 2, 3 |
| `1...3` | `[1,3)` | 1, 2 |
| `{begin: 1, end: 3}` | `[1,3]` | 1, 2, 3 |
| `{begin: 1, end_before: 3}` | `[1,3)` | 1, 2 |
| `{begin_after: 1, end: 3}` | `(1,3]` | 2, 3 |
| `{begin_after: 1, end_before: 3}` | `(1,3)` | 2 |

The last five compare one edge of the column's range against one edge of the
operand. `ends_before` and `starts_after` forbid overlap entirely; `ends_by` and
`starts_by` constrain a single edge and permit it:

| Predicate | SQL | Is exactly |
| --- | --- | --- |
| `ends_before` | `<<` | `upper(column) <= lower(operand)` |
| `ends_by` | `&<` | `upper(column) <= upper(operand)` |
| `starts_after` | `>>` | `lower(column) >= upper(operand)` |
| `starts_by` | `&>` | `lower(column) >= lower(operand)` |
| `adjacent_to` | `-\|-` | the two abut, with no gap and no overlap |

All five compare two ranges — PostgreSQL has no point form of any of them — so
using one on any other column raises.

Each bound key also accepts its plural — `begins`, `begins_after`, `ends` and
`ends_before` — so a range can be written in whichever reads better. Naming the
same end twice, in either form, raises.

An omitted bound is an unbounded end:

```ruby
Player.filter(career_period: {overlaps: {begin: '2026-01-01'}})   # unbounded upper
Player.filter(career_period: {overlaps: {end_before: '2026-01-01'}})  # unbounded lower
```

Naming the same end twice — `{begin: 1, begin_after: 2}` — raises
`ActiveRecord::UnkownFilterError`.

Range equality is written with `eq`, not as a bare value — a Hash filter value
is always read as predicates:

```ruby
Player.filter(career_period: {eq: {begin: '2026-01-01', end_before: '2026-12-31'}}).to_sql
# => "... WHERE players.career_period = '[2026-01-01 00:00:00,2026-12-31 00:00:00)' ..."
```

Relative dates and times
------------------------

This is opt-in. Turn it on once, in an initializer:

```ruby
# config/initializers/activerecord_filter.rb
ActiveRecord::Filter::RelativeTime.enable!
```

Until you do, none of the values below are given any special meaning and every
filter behaves exactly as it does without this feature.

Once enabled, date and time columns (`date`, `datetime`, `time`, `timestamp`)
accept values that are resolved relative to the current time, so a saved filter
keeps meaning the same thing as time passes. Everything is computed in
`Time.zone`, and every value in one query resolves against a single reading of
the clock, so the two sides of a range can never straddle a tick.

The keyword `now` can be used anywhere a time is expected:

```ruby
Property.filter(created_at: {gt: 'now'})
```

For anything more, pass a Hash with an `at` anchor — `now` or any parseable
date/time — alongside the operations to apply to it:

```ruby
Property.filter(created_at: {gt: {at: 'now', add: '7 days'}})
# => "... WHERE properties.created_at > '2026-09-03 14:23:45' ..."

Property.filter(created_at: {lte: {at: '2026-08-02', subtract: '5 months'}})
# => "... WHERE properties.created_at <= '2026-03-02 00:00:00' ..."

Property.filter(created_at: {gt: {at: 'now', start_of: 'day'}})
# => "... WHERE properties.created_at > '2026-08-27 00:00:00' ..."

Property.filter(created_at: {lt: {at: '2027-01-05', end_of: 'month'}})
# => "... WHERE properties.created_at < '2027-01-31 23:59:59.999999' ..."
```

The operations are:

| Operation | Argument | |
| --- | --- | --- |
| `add` | a duration | moves the anchor forward |
| `subtract` | a duration | moves the anchor backward |
| `start_of` | a unit | truncates down to the start of that unit |
| `end_of` | a unit | truncates up to the end of that unit |

A duration is a string of one or more `<amount> <unit>` parts (`'7 days'`,
`'1 year 2 months'`, `'-30 minutes'`), a Hash (`{months: 1, days: 10}`), or a
number of seconds. Units are `second`, `minute`, `hour`, `day`, `week`,
`month`, `quarter` and `year`, singular or plural, and `start_of`/`end_of` take
the same set.

Operations compose, and they are always applied in the order listed above —
shift first, then truncate — regardless of how the Hash is written or
serialized:

```ruby
# The previous calendar month
Property.filter(created_at: {
  gte: {at: 'now', subtract: '1 month', start_of: 'month'},
  lt:  {at: 'now', start_of: 'month'}
})
```

An anchor on its own is just that point in time, which is useful when the
filter is built by a client that always emits the same shape:

```ruby
Property.filter(created_at: {gt: {at: '2026-01-01'}})
```

Relative values work anywhere a literal would, including inside `in` and as a
bare equality:

```ruby
Property.filter(created_at: 'now')
Property.filter(created_at: {in: ['now', {at: 'now', subtract: '1 week'}]})
Property.filter(created_at: {at: 'now', start_of: 'day'})
```

Range columns whose elements are a date or a time — `tsrange`, `tstzrange`,
`daterange` — take relative values too, as a point or in either bound:

```ruby
Property.filter(window: {contains: 'now'})
Property.filter(window: {
  overlaps: {begin: {at: 'now', start_of: 'day'}, end_before: 'now'}
})
Property.filter(span: {contains: {at: 'now', add: '1 day'}})
```

A Ruby Range works the same way, within what Ruby will build:
`('now'..'2027-01-01')` resolves both ends, but a Range cannot mix a keyword
with an `at` Hash, so write the bounds out for that. Ranges over any other
element type are left alone.

Only date/time columns and ranges over them are inspected, and only a Hash with
an `at` key is read as a relative value, so this cannot change the meaning of
any filter that works today. An anchor that will not parse, an unknown
operation, or an unknown unit raises `ActiveRecord::UnkownFilterError`.


It can also filter across associations. Any association (`belongs_to`,
`has_many`, `has_one`, `has_and_belongs_to_many`, `has_many :through`) can be
nested. Single-valued associations (`belongs_to`, `has_one`) are joined for you:

```ruby
Photo.filter(property: {name: 'Empire State'}).to_sql
# => "... LEFT OUTER JOIN properties ON properties.id = photos.property_id ...
# => "... WHERE properties.name = 'Empire State'"
```

Collection associations (`has_many`, `has_and_belongs_to_many`,
`has_many :through`) are matched with a semi-join instead, so a parent that
matches through several associated rows is returned once, and `count` and
pagination stay correct without `DISTINCT`:

```ruby
Account.filter(photos: {format: 'jpg'}).to_sql
# => "... WHERE accounts.id IN (
# =>   SELECT photos.account_id FROM photos
# =>   WHERE photos.format = 'jpg')"

Region.filter(properties: {name: 'Empire State'}).to_sql
# => "... WHERE regions.id IN (
# =>   SELECT properties_regions.region_id FROM properties
# =>   INNER JOIN properties_regions ON properties.id = properties_regions.property_id
# =>   WHERE properties.name = 'Empire State')"
```

The subquery reads only the associated rows (and, for
`has_and_belongs_to_many` or a single-step `has_many :through`, the join or
through table), with the association's scope, the associated class's default
scope, its STI type and any `as:` type applied as they are in a join.

Because there is no join for the association in the outer query, SQL that refers
to the association's table (`.where('photos.id > 0')`, `.order('photos.id')`,
`.select('photos.format')`) will not find it. Join it yourself for that, as
below.

#### Filtering a join you added

If the query joins the collection itself with `joins` or `left_outer_joins`,
the filter's conditions go on that join instead of a semi-join, so they narrow
the joined rows you select, order or group by, not only the parents. This works
whether `joins` comes before or after `filter`:

```ruby
Account.joins(:photos).filter(photos: {format: 'jpg'}).to_sql
# => "SELECT accounts.* FROM accounts
# =>  INNER JOIN photos ON photos.account_id = accounts.id
# =>  WHERE photos.format = 'jpg'"
```

The join is used only at the same path as in the filter: `joins(photos:
:comments)` is used by `filter(photos: {comments: {...}})`, not by
`filter(comments: {...})`. A collection further down that the query doesn't
join is still semi-joined, from the joined table:

```ruby
Account.joins(:photos).filter(photos: {comments: {body: 'nice'}}).to_sql
# => "SELECT accounts.* FROM accounts
# =>  INNER JOIN photos ON photos.account_id = accounts.id
# =>  WHERE photos.id IN (SELECT comments.photo_id FROM comments WHERE comments.body = 'nice')"
```

Every filter on that association is then a condition on the same joined row,
as a `where` on the joined table would be. With the join, `true`/`false`/`nil`
test whether the joined row exists
(`photos.id IS NOT NULL` / `photos.id IS NULL`). Joining the
`has_and_belongs_to_many` association (`joins(:tags)`) also counts as joining
its join table for a filter on the join table.

Only association names are recognised: a SQL string join
(`joins("INNER JOIN photos ...")`) or an Arel join node is not, and the filter
still semi-joins. A join that a `filter_on` declares with `joins:` is an
association join like any other, so a collection filter at the same path uses
it too. `eager_load` and `includes` are not used either, so the records they
load keep all of their associated rows; the filter only narrows the parents:

```ruby
Account.eager_load(:photos).filter(photos: {format: 'jpg'}).to_sql
# => "SELECT accounts.id AS t0_r0, ..., photos.id AS t1_r0, ... FROM accounts
# =>  LEFT OUTER JOIN photos ON photos.account_id = accounts.id
# =>  WHERE accounts.id IN (SELECT photos.account_id FROM photos WHERE photos.format = 'jpg')"
```

#### Filters the subquery doesn't support yet

These raise `ActiveRecord::UnkownFilterError` unless the query joins the
association itself (see above), in which case the filter uses that join:

- a `has_many :through` of another `:through`, or one with `source_type:`
- a `:through` whose target and through association use the same table, or
  whose filter joins the through table a second time
- an association scope, or the associated model's default scope, that joins,
  eager loads or sets `from`
- a filter inside the collection that uses a `filter_on` declared with `joins:`
- a composite key on the association

```ruby
Account.filter(comment_photos: {format: 'jpg'})  # has_many :comment_photos, through: :comments, source: :photo
# ActiveRecord::UnkownFilterError: Unsupported filter on Account#comment_photos: it is a
# has_many :through another :through. Collection filters are matched with a subquery,
# which does not support this yet. To filter on a join instead, join the association in
# the query (joins or left_outer_joins, at the same path as in the filter).

Account.joins(:comment_photos).filter(comment_photos: {format: 'jpg'}).to_sql
# => "SELECT accounts.* FROM accounts
# =>  INNER JOIN photos photos_accounts_join ON photos_accounts_join.account_id = accounts.id
# =>  INNER JOIN comments ON comments.photo_id = photos_accounts_join.id
# =>  INNER JOIN photos ON photos.id = comments.photo_id
# =>  WHERE photos.format = 'jpg'"
```

Support for these in the subquery is planned (TODO). An association scope that
takes the owner as an argument raises Rails' `ArgumentError`, as joining it
does.

An owner with a composite primary key keeps the plain join for conditions
(`LEFT OUTER JOIN books ON ... WHERE books.title = 'x'`), so it can still
return a parent once per matching row. Presence (`true`/`false`/`nil`) on its
collections raises `ActiveRecord::UnkownFilterError` unless there is a counter
cache. Both are tracked in
[#39](https://github.com/malomalo/activerecord-filter/issues/39).

Models on a [Sunstone](https://github.com/malomalo/sunstone) connection
(`Model.sunstone?` is true) keep the join for every collection filter, as
before, because Sunstone turns the joined predicates into a nested filter for
its remote API. Nothing above raises for them.

Each association filter on a collection is its own "has a matching row"
condition. Only the conditions inside one association's value are tested against
the same associated row. Repeating the association in another key, in another
`filter` call, or in a top-level `AND`/`OR` array makes a separate condition:

```ruby
Account.filter(photos: {format: 'jpg', tags: {overlaps: ['cute']}})      # one photo is a cute jpg
Account.filter(photos: {format: 'jpg'}).filter(photos: {format: 'png'})  # has a jpg photo and has a png photo
Account.filter(photos: {format: 'jpg'}, photo_ids: [42])                 # has a jpg photo and has photo 42
```

Pass `true`/`false` (or `nil`, which means the same as `false`) against an
association to filter on its presence:

```ruby
Account.filter(photos: true).to_sql   # accounts that have photos
Account.filter(photos: false).to_sql  # accounts with no photos
```

A `has_many` with a counter cache column (e.g. `photos_count`) answers this from
the column. Without one, and for `has_and_belongs_to_many` and
`has_many :through`, it uses the same semi-join, written `NOT EXISTS` for
`false`/`nil`.

A condition that is true of `NULL` (`photos: {format: nil}`) matches a photo that
exists with that value, not an account that has no photos. That includes the
associated id: every photo has one, so `photo_ids: nil` and `photos: {id: nil}`
match nothing. Use `photos: false` (or `nil`) for "has no photos".

A `has_and_belongs_to_many` join table can be filtered directly, by its name,
when the filter starts with the association's foreign key. It is semi-joined
the same way, reading only the join table (the associated row is not checked):

```ruby
Region.filter(regions_regions: {parent_id: 42}).to_sql
# => "... WHERE regions.id IN (
# =>   SELECT regions_regions.child_id FROM regions_regions
# =>   WHERE regions_regions.parent_id = 42)"
```

A `filter_on` that declares `joins: :photos` still joins it at the top level,
so it can still return a parent once per matching row.

Sorting by a collection association is done by
[activerecord-sort](https://github.com/malomalo/activerecord-sort). A `DISTINCT`
is no longer needed after a collection filter, and activerecord-sort#24 (open)
makes `.distinct` work after a relation sort. The sort's join sits outside the
filter's subquery, so an aggregate sort ranks each parent by all of its
associated rows, not only the ones the filter matched. That needs an
activerecord-sort that includes malomalo/activerecord-sort#25 (open), which
keeps its join out of `left_outer_joins_values`. With an older
activerecord-sort, the filter sees the sort's `left_outer_joins` as a join you
added and filters on it, so the sort only sees the matching rows. Combining a
collection filter with a relation sort has not been run against the real
activerecord-sort.

For a polymorphic association, scope it to a type with `as:`:

```ruby
View.filter(subject: {as: 'Property', name: 'Name'}).to_sql
```

Combining conditions with AND / OR
----------------------------------

Pass an array to group conditions. Use the strings `'AND'` / `'OR'` as
separators, and nest arrays for precedence:

```ruby
Property.filter([{id: 10}, 'OR', {name: 'name'}]).to_sql
# => "... WHERE ((properties.id = 10) OR (properties.name = 'name'))"

Property.filter([{id: 10}, 'AND', [{id: 10}, 'OR', {name: 'name'}]]).to_sql
# => "... WHERE properties.id = 10 AND ((properties.id = 10) OR (properties.name = 'name'))"
```
