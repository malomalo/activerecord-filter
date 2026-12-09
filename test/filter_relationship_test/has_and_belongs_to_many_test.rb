require 'test_helper'

class HABTMTest < ActiveSupport::TestCase

  schema do
    create_table "properties", force: :cascade do |t|
      t.string   "name",                 limit: 255
    end

    create_table "regions", force: :cascade do |t|
      t.string 'name', limit: 255
    end
    
    create_table "properties_regions", id: false, force: :cascade do |t|
      t.integer "property_id", null: false
      t.integer "region_id",  null: false
    end
    
    create_table "regions_regions", id: false, force: :cascade do |t|
      t.integer "parent_id", null: false
      t.integer "child_id",  null: false
    end
  end

  class Property < ActiveRecord::Base
    has_and_belongs_to_many :regions
  end

  class Region < ActiveRecord::Base
    has_and_belongs_to_many :properties
    has_and_belongs_to_many :parents, join_table: 'regions_regions', class_name: 'Region', foreign_key: 'child_id', association_foreign_key: 'parent_id'
    has_and_belongs_to_many :children, join_table: 'regions_regions', class_name: 'Region', foreign_key: 'parent_id', association_foreign_key: 'child_id'
  end
  
  # test '::filter :habtm => INT' do
  #   r1 = create(:region)
  #   r2 = create(:region)
  #   r3 = create(:region)
  #   p1 = create(:property)
  #   p2 = create(:property, :regions => [r1, r3])
  #
  #   assert_equal [p2], Property.filter(:regions => r1.id)
  #   assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), Property.filter(:regions => 1).to_sql.strip.gsub('"', ''))
  #     SELECT properties.* FROM properties
  #     INNER JOIN properties_regions ON properties_regions.property_id = properties.id
  #     WHERE properties_regions.region_id = 1
  #   SQL
  # end

  # test '::filter :habtm_with_with_self => INT' do
  #   r1 = create(:region)
  #   r2 = create(:region, :parents => [r1])
  #   r3 = create(:region, :parents => [r1, r2])
  #
  #   assert_equal [r1].map(&:id), Region.filter(:children => r2.id).map(&:id)
  #   query = Region.filter(:children => r1.id)
  #   assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
  #     SELECT regions.* FROM regions
  #     INNER JOIN regions_regions regions_children ON regions_children.parent_id = regions.id
  #     WHERE regions_children.child_id = #{r1.id}
  #   SQL
  #
  #   assert_equal [r2, r3].map(&:id), Region.filter(:parents => r1.id).map(&:id)
  #   query = Region.filter(:parents => r1.id)
  #   assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
  #     SELECT regions.* FROM regions
  #     INNER JOIN regions_regions regions_parents ON regions_parents.child_id = regions.id
  #     WHERE regions_parents.parent_id = #{r1.id}
  #   SQL
  # end

  # Tests in this class share one database; the row-level tests below assume
  # nothing else is in these tables.
  setup do
    [Region, Property].each(&:delete_all)
    ActiveRecord::Base.connection.execute('DELETE FROM properties_regions')
  end

  test '::filter :habtm => nil/BOOL' do
    p1 = Property.create!(name: 'p1')
    p2 = Property.create!(name: 'p2')
    both = Region.create!(name: 'both', properties: [p1, p2])
    one = Region.create!(name: 'one', properties: [p1])
    none = Region.create!(name: 'none')

    [false, 'false', nil].each do |value|
      query = Region.filter(properties: value)
      assert_equal [none.id], query.map(&:id), "properties: #{value.inspect}"
      assert_equal 1, query.count
    end

    [true, 'true'].each do |value|
      query = Region.filter(properties: value)
      assert_equal [both.id, one.id].sort, query.map(&:id).sort, "properties: #{value.inspect}"
      assert_equal 2, query.count
    end

    # Combines with other filters
    assert_equal [one.id], Region.filter(properties: true, name: 'one').map(&:id)
    assert_equal [none.id], Region.filter(properties: nil, name: 'none').map(&:id)
    assert_equal [], Region.filter(properties: nil, name: 'one').map(&:id)
  end

  test '::filter :habtm => self-referential nesting' do
    root = Region.create!(name: 'root')
    a = Region.create!(name: 'a', parents: [root])
    b = Region.create!(name: 'b', parents: [root])
    # c reaches root through two different parents
    c = Region.create!(name: 'c', parents: [a, b])
    d = Region.create!(name: 'd', parents: [c])

    assert_equal [c.id], Region.filter(parents: {parents: {name: 'root'}}).map(&:id)
    assert_equal 1, Region.filter(parents: {parents: {name: 'root'}}).count
    assert_equal [d.id], Region.filter(parents: {parents: {parents: {name: 'root'}}}).map(&:id)
    assert_equal [a.id, b.id, c.id, d.id].sort, Region.filter(parents: true).map(&:id).sort
    assert_equal [root.id], Region.filter(parents: nil).map(&:id)
    # presence nested under an aliased table: has a parent that has no parents
    assert_equal [a.id, b.id].sort, Region.filter(parents: {parents: false}).map(&:id).sort
  end

  test '::filter :habtm => FILTER does not multiply parents matching through several rows' do
    p1 = Property.create!(name: 'Region A')
    p2 = Property.create!(name: 'Region B')
    p3 = Property.create!(name: 'Other')
    both = Region.create!(name: 'both', properties: [p1, p2])
    one = Region.create!(name: 'one', properties: [p1])
    Region.create!(name: 'other', properties: [p3])
    Region.create!(name: 'none')

    query = Region.filter(properties: {name: {ilike: 'Region%'}})

    assert_equal [both.id, one.id].sort, query.map(&:id).sort
    assert_equal 2, query.count
    assert_equal 2, query.distinct.count
    assert_equal [2], query.distinct.pluck(Arel.sql('COUNT(*)'))
    assert_equal [both.id, one.id].sort, query.limit(2).map(&:id).sort
  end

  test '::filter :habtm_with_with_self => FILTER' do
    query = HABTMTest::Region.filter(properties: {name: 'Property'})
    assert_sql(<<-SQL, query)
      SELECT regions.* FROM regions
      WHERE regions.id IN (
        SELECT properties_regions.region_id FROM properties
        INNER JOIN properties_regions ON properties.id = properties_regions.property_id
        WHERE properties.name = 'Property'
      )
    SQL
  end

  test '::filter :habtm_with_with_self => FILTER ON JOIN TABLE' do
    query = HABTMTest::Region.filter(regions_regions: {parent_id: 42})
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT regions.* FROM regions
      LEFT OUTER JOIN regions_regions ON regions_regions.child_id = regions.id
      WHERE regions_regions.parent_id = 42
    SQL

    query = HABTMTest::Region.filter(regions_regions: {child_id: 42})
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT regions.* FROM regions
      LEFT OUTER JOIN regions_regions ON regions_regions.parent_id = regions.id
      WHERE regions_regions.child_id = 42
    SQL
  end

  test '::filter :habtm_with_with_self => FILTER ON TABLE AND JOIN TABLE' do
    query = HABTMTest::Region.filter(regions_regions: {parent_id: 42}, name: 'name')
    assert_equal(<<-SQL.strip.gsub(/\s+/, ' '), query.to_sql.strip.gsub('"', ''))
      SELECT regions.* FROM regions
      LEFT OUTER JOIN regions_regions ON regions_regions.child_id = regions.id
      WHERE regions_regions.parent_id = 42
        AND regions.name = 'name'
    SQL
  end

  # The correlation is outside the derived table, so the subquery's own
  # `regions` does not capture it.
  test '::filter :habtm => false on a self-referential HABTM reads only the target and join table' do
    assert_sql(<<-SQL, Region.filter(parents: false))
      SELECT regions.* FROM regions
      WHERE NOT (EXISTS (
        SELECT 1 FROM (
          SELECT regions_regions.child_id FROM regions
          INNER JOIN regions_regions ON regions.id = regions_regions.parent_id
        ) collection_matches
        WHERE collection_matches.child_id = regions.id
      ))
    SQL
  end

  # The target's filter joins regions_regions again, under an alias the
  # filter's predicates would not know, so this keeps the owner-side subquery.
  test '::filter :habtm => a filter that joins the join table again falls back' do
    assert_sql(<<-SQL, Region.filter(parents: {regions_regions: {parent_id: 42}}))
      SELECT regions.* FROM regions
      WHERE regions.id IN (
        SELECT regions.id FROM regions
        LEFT OUTER JOIN regions_regions ON regions_regions.child_id = regions.id
        LEFT OUTER JOIN regions parents_regions ON parents_regions.id = regions_regions.parent_id
        WHERE regions_regions.parent_id = 42 AND parents_regions.id IS NOT NULL
      )
    SQL
  end

  test '::filter :habtm_with_with_self => FILTER ON JOIN TABLE RELATION' do
    query = HABTMTest::Region.filter(parents: { id: 42 })
    assert_sql(<<-SQL, query)
      SELECT regions.* FROM regions
      WHERE regions.id IN (
        SELECT regions_regions.child_id FROM regions
        INNER JOIN regions_regions ON regions.id = regions_regions.parent_id
        WHERE regions.id = 42
      )
    SQL
  end

end