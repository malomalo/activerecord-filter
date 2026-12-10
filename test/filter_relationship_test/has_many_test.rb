require 'test_helper'

class HasManyFilterTest < ActiveSupport::TestCase

  schema do
    create_table "accounts", force: :cascade do |t|
      t.string   "name",                 limit: 255
      t.string   "code"
      t.integer  'photos_count', null: false, default: 0
    end

    create_table "photos", force: :cascade do |t|
      t.integer  "account_id"
      t.integer  "property_id"
      t.string   "format",                 limit: 255
      t.string   "tags", array: true, default: [], null: false
      t.string   "account_code"
      t.boolean  "hidden", null: false, default: false
      t.string   "owner_type"
      t.integer  "owner_id"
    end
    create_table "properties" do |t|
      t.string   "name",                    limit: 255
      t.string   "state",                    limit: 255
    end
  end

  class Account < ActiveRecord::Base
    has_many :photos
    has_many :attachments, as: :owner, class_name: 'HasManyFilterTest::Photo'
    has_many :coded_photos, -> { where(hidden: false) }, class_name: 'HasManyFilterTest::Photo', primary_key: :code, foreign_key: :account_code
    has_many :named_photos, ->(account) { where(format: account.name) }, class_name: 'HasManyFilterTest::Photo'
  end

  class Photo < ActiveRecord::Base
    belongs_to :account, counter_cache: true
    belongs_to :property
    belongs_to :owner, polymorphic: true
    filter_on :no_properties_where_state_is_null, "LEFT OUTER JOIN \"properties\" ON \"properties\".\"id\" = \"photos\".\"property_id\" AND \"properties\".\"state\" IS NULL" do |klass, table, key, value, join_dependency|
      Property.arel_table['id'].eq(nil)
    end
  end

  class Property < ActiveRecord::Base
    has_many :photos
  end

  test "::filter has_many: BOOL (with counter_cache)" do
    query = Account.filter(photos: true)
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT accounts.* FROM accounts
      WHERE accounts.photos_count > 0
    SQL

    query = Account.filter(photos: "true")
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT accounts.* FROM accounts
      WHERE accounts.photos_count > 0
    SQL


    query = Account.filter(photos: false)
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT accounts.* FROM accounts
      WHERE accounts.photos_count = 0
    SQL

    query = Account.filter(photos: "false")
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT accounts.* FROM accounts
      WHERE accounts.photos_count = 0
    SQL
  end

  # Tests in this class share one database; the row-level tests below assume
  # nothing else is in these tables.
  setup do
    [Photo, Property, Account].each(&:delete_all)
  end

  # properties has no photos_count column, so there is no counter cache to use.
  test "::filter has_many: nil/BOOL without a counter cache" do
    with_two = Property.create!(name: 'with two')
    2.times { Photo.create!(property: with_two) }
    with_one = Property.create!(name: 'with one')
    Photo.create!(property: with_one)
    without = Property.create!(name: 'without')

    [false, 'false', nil].each do |value|
      query = Property.filter(photos: value)
      assert_equal [without.id], query.map(&:id), "photos: #{value.inspect}"
      assert_equal 1, query.count
    end

    [true, 'true'].each do |value|
      query = Property.filter(photos: value)
      assert_equal [with_two.id, with_one.id].sort, query.map(&:id).sort, "photos: #{value.inspect}"
      assert_equal 2, query.count
    end

    # NOT EXISTS, not NOT IN: PostgreSQL only plans the former as an anti-join,
    # and NOT IN over a large subquery is quadratic. Only photos is read.
    assert_sql(<<-SQL, Property.filter(photos: false))
      SELECT properties.* FROM properties
      WHERE NOT (EXISTS (
        SELECT 1 FROM (
          SELECT photos.property_id FROM photos
        ) collection_matches
        WHERE collection_matches.property_id = properties.id
      ))
    SQL

    assert_sql(<<-SQL, Property.filter(photos: true))
      SELECT properties.* FROM properties
      WHERE properties.id IN (SELECT photos.property_id FROM photos)
    SQL
  end

  test "::filter has_many: nil/BOOL still uses the counter cache when there is one" do
    assert_sql(<<-SQL, Account.filter(photos: nil))
      SELECT accounts.* FROM accounts WHERE accounts.photos_count = 0
    SQL
  end

  test "::filter has_many: FILTER does not multiply parents matching through several rows" do
    both = Account.create!(name: 'both')
    both.photos.create!(format: 'jpg')
    both.photos.create!(format: 'jpg')
    one = Account.create!(name: 'one')
    one.photos.create!(format: 'jpg')
    other = Account.create!(name: 'other')
    other.photos.create!(format: 'png')
    Account.create!(name: 'none')

    query = Account.filter(photos: {format: 'jpg'})

    assert_equal [both.id, one.id].sort, query.map(&:id).sort
    assert_equal 2, query.count
    assert_equal 2, query.distinct.count
    assert_equal [2], query.distinct.pluck(Arel.sql('COUNT(*)'))
    assert_equal [both.id, one.id].sort, query.limit(2).map(&:id).sort
  end

  # An owner with no photos is one all-NULL row once the association is LEFT
  # JOINed, which `format IS NULL` would match. The filter has to match a photo.
  test "::filter has_many: a NULL condition matches an existing row, not a missing one" do
    null_format = Account.create!(name: 'null format')
    null_format.photos.create!(format: nil)
    Account.create!(name: 'jpg').photos.create!(format: 'jpg')
    Account.create!(name: 'no photos')

    assert_equal [null_format.id], Account.filter(photos: {format: nil}).map(&:id)
    assert_equal [null_format.id], Account.filter(photos: {format: false}).map(&:id)
  end

  test "::filter has_many: collection nested under a belongs_to does not multiply" do
    account = Account.create!(name: 'account')
    jpgs = 2.times.map { account.photos.create!(format: 'jpg') }
    other = Account.create!(name: 'other')
    other.photos.create!(format: 'png')

    query = Photo.filter(account: {photos: {format: 'jpg'}})

    # every photo of a matching account, once each
    assert_equal jpgs.map(&:id).sort, query.map(&:id).sort
    assert_equal 2, query.count
  end

  test "::filter has_many: collection nested under a collection does not multiply" do
    shared = Property.create!(name: 'shared')
    2.times { Photo.create!(property: shared, format: 'jpg') }
    account = Account.create!(name: 'account')
    2.times { account.photos.create!(property: shared, format: 'png') }
    Account.create!(name: 'unrelated').photos.create!(format: 'png')

    query = Account.filter(photos: {property: {photos: {format: 'jpg'}}})

    assert_equal [account.id], query.map(&:id)
    assert_equal 1, query.count
  end

  test "::filter has_many: separate conditions on the same association are independent" do
    both = Account.create!(name: 'both')
    both.photos.create!(format: 'jpg')
    png = both.photos.create!(format: 'png')
    Account.create!(name: 'only jpg').photos.create!(format: 'jpg')

    # Only conditions inside one association's value are tested against the same
    # row; every other way of repeating the association is its own subquery.
    assert_equal [both.id], Account.filter([{photos: {format: 'jpg'}}, 'AND', {photos: {format: 'png'}}]).map(&:id)
    assert_equal [both.id], Account.filter(photos: {format: 'jpg'}, photo_ids: [png.id]).map(&:id)
  end

  test "::filter has_many: FILTER" do
    query = Account.filter(photos: {format: 'jpg'})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.format = 'jpg'
      )
    SQL

    query = Account.filter(photos: {tags: {overlaps: ['cute']}})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.tags && '{cute}'
      )
    SQL
  end

  test "::filter nested relationships" do
    query = Account.filter(photos: {property: {name: 'Name'}})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        LEFT OUTER JOIN properties ON properties.id = photos.property_id
        WHERE properties.name = 'Name'
      )
    SQL

    query = Account.filter(photos: [ { property: { name: 'Name' } } ])
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        LEFT OUTER JOIN properties ON properties.id = photos.property_id
        WHERE properties.name = 'Name'
      )
    SQL

    # Both conditions stay inside one subquery, so they must hold on the same photo.
    query = Account.filter(photos: [ { property: { name: 'Name' } }, { account: { name: 'Person' } } ])
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        LEFT OUTER JOIN properties ON properties.id = photos.property_id
        LEFT OUTER JOIN accounts ON accounts.id = photos.account_id
        WHERE properties.name = 'Name'
          AND accounts.name = 'Person'
      )
    SQL
  end

  test "::filter has_many: INT" do
    query = Account.filter(photos: 1)
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.id = 1
      )
    SQL
  end

  test "::filter has_many_ids: INT" do
    query = Account.filter(photo_ids: 1)
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.id = 1
      )
    SQL
  end

  test "::filter has_many_ids: [INT]" do
    query = Account.filter(photo_ids: [1, 2])
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.id IN (1, 2)
      )
    SQL
  end

  test "::filter filter_on with proc joins" do
    photos_table = Photo.arel_table
    accounts_table = Account.arel_table

    Account.filter_on :by_format, -> (value) {
      if value.is_a?(Array) && value.size > 1
        accounts_table.join(photos_table).on(
          photos_table[:account_id].eq(accounts_table[:id])
        ).join_sources
      else
        :photos
      end
    } do |klass, table, key, value, relation_trail, alias_tracker|
      if value.is_a?(Array)
        children = value.map { |v| photos_table[:format].eq(v) }
        Arel::Nodes::And.new(children)
      else
        photos_table[:format].eq(value)
      end
    end

    query = Account.filter(by_format: 'jpg')
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      LEFT OUTER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL

    query = Account.filter(by_format: ['jpg', 'png'])
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg' AND photos.format = 'png'
    SQL
  ensure
    Account.filters.delete('by_format')
  end

  test "::filter filter_on with arel join node" do
    photos_table = Photo.arel_table
    accounts_table = Account.arel_table

    join_node = accounts_table.join(photos_table).on(
      photos_table[:account_id].eq(accounts_table[:id])
    ).join_sources.first

    Account.filter_on :with_photo_format, join_node do |klass, table, key, value, relation_trail, alias_tracker|
      photos_table[:format].eq(value)
    end

    query = Account.filter(with_photo_format: 'jpg')
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      WHERE photos.format = 'jpg'
    SQL
  ensure
    Account.filters.delete('with_photo_format')
  end

  test "::filter filter_on" do
    query = Photo.filter(no_properties_where_state_is_null: true)

    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT photos.* FROM photos
      LEFT OUTER JOIN properties ON properties.id = photos.property_id AND properties.state IS NULL
      WHERE properties.id IS NULL
    SQL
  end

  # Each filter call on a collection is its own "has a matching row" condition,
  # so string and symbol keys behave identically and neither shares a row.
  test "::filter chained calls with string and symbol keys are independent conditions" do
    query = Account.filter('photos' => {'format' => 'jpg'}).filter(photos: {format: 'png'})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.format = 'jpg'
      ) AND accounts.id IN (
        SELECT photos.account_id FROM photos
        WHERE photos.format = 'png'
      )
    SQL

    both = Account.create!(name: 'both')
    both.photos.create!(format: 'jpg')
    both.photos.create!(format: 'png')
    only_jpg = Account.create!(name: 'only jpg')
    only_jpg.photos.create!(format: 'jpg')

    assert_equal [both.id], query.map(&:id)
  end

  # The subquery reads photos only; accounts is not read a second time.
  test "::filter has_many: as: selects the owner id and checks the owner type" do
    account = Account.create!(name: 'account')
    Photo.create!(owner: account, format: 'jpg')
    Photo.create!(owner: account, format: 'jpg')
    # same id under another owner type
    other = Account.create!(name: 'other')
    Photo.create!(owner_type: 'HasManyFilterTest::Property', owner_id: other.id, format: 'jpg')
    Account.create!(name: 'none')
  
    assert_sql(<<-SQL, Account.filter(attachments: {format: 'jpg'}))
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT photos.owner_id FROM photos
        WHERE photos.owner_type = 'HasManyFilterTest::Account' AND photos.format = 'jpg'
      )
    SQL
    assert_equal [account.id], Account.filter(attachments: {format: 'jpg'}).map(&:id)
    assert_equal [account.id], Account.filter(attachments: true).map(&:id)
    assert_equal (Account.pluck(:id) - [account.id]).sort, Account.filter(attachments: false).map(&:id).sort
  end
  
  test "::filter has_many: the association scope, primary_key: and foreign_key: apply" do
    account = Account.create!(name: 'coded', code: 'A1')
    Photo.create!(account_code: 'A1', format: 'jpg')
    hidden_only = Account.create!(name: 'hidden', code: 'B2')
    Photo.create!(account_code: 'B2', format: 'jpg', hidden: true)
    # account_id points at hidden_only, but this association goes by code
    Photo.create!(account_id: hidden_only.id, format: 'jpg')
  
    query = Account.filter(coded_photos: {format: 'jpg'})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.code IN (
        SELECT photos.account_code FROM photos
        WHERE photos.hidden = FALSE AND photos.format = 'jpg'
      )
    SQL
    assert_equal [account.id], query.map(&:id)
    assert_equal [account.id], Account.filter(coded_photos: true).map(&:id)
    assert_equal [hidden_only.id], Account.filter(coded_photos: false).map(&:id)
  end
  
  # The join form already raised for this; the filter still does.
  test "::filter has_many: a scope that takes the owner still raises" do
    assert_raises(ArgumentError) { Account.filter(named_photos: {format: 'jpg'}).to_a }
    assert_raises(ArgumentError) { Account.filter(named_photos: true).to_a }
  end
  
  # A filter_on that declares joins: can't be used in the subquery; its join
  # was written to be added to the owner's query. It raises unless the query
  # joins the association, whose join it then uses.
  test "::filter has_many filter_on" do
    error = assert_raises(ActiveRecord::UnkownFilterError) do
      Account.filter(photos: {no_properties_where_state_is_null: true}).to_sql
    end
    assert_match(/HasManyFilterTest::Account#photos: the filter uses a filter_on declared with joins:/, error.message)

    expected = <<-SQL
      SELECT accounts.* FROM accounts
      INNER JOIN photos ON photos.account_id = accounts.id
      LEFT OUTER JOIN properties ON properties.id = photos.property_id AND properties.state IS NULL
      WHERE properties.id IS NULL
    SQL
    assert_sql(expected, Account.joins(:photos).filter(photos: {no_properties_where_state_is_null: true}))
    assert_sql(expected, Account.filter(photos: {no_properties_where_state_is_null: true}).joins(:photos))
  end

  # test "::filter :has_many with lambda" do
  #   a1 = create(:property)
  #   a2 = create(:property)
  #   create(:lease, :property => a1)
  #   create(:sublease, :property => a2)
  #
  #   assert_equal [a1], Property.filter(:listings => { :type => 'lease'} )
  #   assert_equal [a2], Property.filter(:listings => { :type => 'sublease'} )
  # end

end
