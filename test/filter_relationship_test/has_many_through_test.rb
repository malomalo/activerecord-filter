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
    end
    
    create_table "regions" do |t|
      t.string   "name",                    limit: 255
    end
  end

  class Account < ActiveRecord::Base
    has_many :localities, as: :record
    has_many :regions, through: :localities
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

  # TODO: Optimize this test to use the foreign_key instead of doing the extra join when where is only on id
  test "::filter has_many_through_polymorhic_ids: id" do
    query = Account.filter(region_ids: 10)
    assert_sql(<<-SQL, query)
      SELECT accounts.* FROM accounts
      WHERE accounts.id IN (
        SELECT accounts.id FROM accounts
        LEFT OUTER JOIN localities ON
          localities.record_type = 'HasManyThroughFilterTest::Account'
          AND localities.record_id = accounts.id
        LEFT OUTER JOIN regions ON
          regions.id = localities.region_id
        WHERE regions.id = 10 AND regions.id IS NOT NULL
      )
    SQL
  end

end