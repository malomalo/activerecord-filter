require 'test_helper'

class HasManyThroughFilterTest < ActiveSupport::TestCase

  schema do
    create_table "accounts", force: :cascade do |t|
      t.string   "name",                 limit: 255
    end
    
    create_table "localities", force: :cascade do |t|
      t.string   "record_type"
      t.integer  "record_id"
      t.integer  "region_id"
      t.boolean  "active", null: false, default: true
    end
    
    create_table "regions" do |t|
      t.string   "name",                    limit: 255
    end
  end

  class Account < ActiveRecord::Base
    has_many :localities, as: :record
    has_many :regions, through: :localities
    has_many :active_regions, -> { where(localities: {active: true}) }, through: :localities, source: :region
    has_many :region_localities, through: :regions, source: :localities
  end

  class Locality < ActiveRecord::Base
    belongs_to :subject, polymorphic: true
    belongs_to :region
  end

  class Region < ActiveRecord::Base
    has_many :localities
  end

  # Tests in this class share one database; the row-level tests below assume
  # nothing else is in these tables.
  setup do
    [Locality, Region, Account].each(&:delete_all)
  end

  test "::filter has_many_through: nil/BOOL" do
    r1 = Region.create!(name: 'Region A')
    r2 = Region.create!(name: 'Region B')
    both = Account.create!(name: 'both', regions: [r1, r2])
    one = Account.create!(name: 'one', regions: [r1])
    none = Account.create!(name: 'none')

    [false, 'false', nil].each do |value|
      query = Account.filter(regions: value)
      assert_equal [none.id], query.map(&:id), "regions: #{value.inspect}"
      assert_equal 1, query.count
    end

    [true, 'true'].each do |value|
      query = Account.filter(regions: value)
      assert_equal [both.id, one.id].sort, query.map(&:id).sort, "regions: #{value.inspect}"
      assert_equal 2, query.count
    end
  end

  test "::filter has_many_through: FILTER does not multiply parents matching through several rows" do
    r1 = Region.create!(name: 'Region A')
    r2 = Region.create!(name: 'Region B')
    r3 = Region.create!(name: 'Other')
    both = Account.create!(name: 'both', regions: [r1, r2])
    one = Account.create!(name: 'one', regions: [r1])
    Account.create!(name: 'other', regions: [r3])
    Account.create!(name: 'none')

    query = Account.filter(regions: {name: {ilike: 'Region%'}})

    assert_equal [both.id, one.id].sort, query.map(&:id).sort
    assert_equal 2, query.count
    assert_equal 2, query.distinct.count
    assert_equal [2], query.distinct.pluck(Arel.sql('COUNT(*)'))
    assert_equal [both.id, one.id].sort, query.limit(2).map(&:id).sort
  end

  # A scope on the :through association that refers to the through table.
  test "::filter has_many_through: the association scope applies" do
    r1 = Region.create!(name: 'Region A')
    r2 = Region.create!(name: 'Region B')
    active = Account.create!(name: 'active')
    Locality.create!(record_type: Account.polymorphic_name, record_id: active.id, region: r1)
    inactive = Account.create!(name: 'inactive')
    Locality.create!(record_type: Account.polymorphic_name, record_id: inactive.id, region: r2, active: false)

    query = Account.filter(active_regions: {name: {ilike: 'Region%'}})
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT localities.record_id FROM regions
        INNER JOIN localities ON regions.id = localities.region_id
          AND localities.record_type = 'HasManyThroughFilterTest::Account'
        WHERE localities.active = TRUE AND regions.name ILIKE 'Region%'
      )
    SQL
    assert_equal [active.id], query.map(&:id)
    assert_equal [active.id], Account.filter(active_regions: true).map(&:id)
    assert_equal [inactive.id], Account.filter(active_regions: false).map(&:id)
  end

  # A :through of a :through has a longer chain than the subquery handles. It
  # raises unless the query joins the association, whose join it then uses.
  test "::filter nested has_many_through raises unless joined" do
    error = assert_raises(ActiveRecord::UnkownFilterError) { Account.filter(region_localities: {id: 10}).to_sql }
    assert_match(/HasManyThroughFilterTest::Account#region_localities: it is a has_many :through another :through/, error.message)
    assert_raises(ActiveRecord::UnkownFilterError) { Account.filter(region_localities: true).to_sql }

    assert_sql(<<-SQL, Account.joins(:region_localities).filter(region_localities: {id: 10}))
      SELECT accounts.* FROM accounts
      INNER JOIN localities localities_accounts_join ON
        localities_accounts_join.record_type = 'HasManyThroughFilterTest::Account'
        AND localities_accounts_join.record_id = accounts.id
      INNER JOIN regions ON regions.id = localities_accounts_join.region_id
      INNER JOIN localities ON localities.region_id = regions.id
      WHERE localities.id = 10
    SQL
  end

  # TODO: Optimize this test to use the foreign_key instead of doing the extra join when where is only on id
  test "::filter has_many_through_polymorhic_ids: id" do
    query = Account.filter(region_ids: 10)
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT localities.record_id FROM regions
        INNER JOIN localities ON
          regions.id = localities.region_id
          AND localities.record_type = 'HasManyThroughFilterTest::Account'
        WHERE regions.id = 10
      )
    SQL
  end

end