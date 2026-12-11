# frozen_string_literal: true

module ActiveRecord::Filter::RelationExtension

  def initialize(*, **)
    @filters = []
    super
  end

  def initialize_copy(other)
    @filters = @filters.deep_dup
    super
  end

  def clean_filters(value)
    if value.class.name == 'ActionController::Parameters'.freeze
      value.to_unsafe_h
    elsif value.is_a?(Array)
      value.map { |v| clean_filters(v) }
    else
      value
    end
  end

  def filter(filters)
    filters = clean_filters(filters)

    if filters.nil? || filters.empty?
      self
    else
      spawn.filter!(filters)
    end
  end

  def filter!(filters)
    js = ActiveRecord::PredicateBuilder.filter_joins(klass, filters)
    js.flatten.each do |j|
      if j.is_a?(String)
        joins!(j)
      elsif j.is_a?(Arel::Nodes::Join)
        joins!(j)
      elsif j.present?
        left_outer_joins!(j)
      end
    end
    @filters << filters
    self
  end

  def filter_clause_factory
    @filter_clause_factory ||= ActiveRecord::Filter::FilterClauseFactory.new(klass, predicate_builder)
  end

  if ActiveRecord.version >= "8.1"
    def build_arel(aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(model.connection_pool, table.name, [])
      my_alias_tracker.filter_joined_associations = filter_joined_associations
      build_filters(arel, my_alias_tracker)
      arel
    end
  elsif ActiveRecord.version >= "7.2"
    def build_arel(connection, aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(model.connection_pool, table.name, [])
      my_alias_tracker.filter_joined_associations = filter_joined_associations
      build_filters(arel, my_alias_tracker)
      arel
    end
  else
    def build_arel(aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(connection, table.name, [])
      my_alias_tracker.filter_joined_associations = filter_joined_associations
      build_filters(arel, my_alias_tracker)
      arel
    end
  end
  
  def build_filters(manager, alias_tracker)
    @filters.each do |filters|
      manager.where(filter_clause_factory.build(filters, alias_tracker).ast)
    end
  end

  private

  # The associations this query joins with `joins`/`left_outer_joins`. A
  # collection filter at one of these paths filters that join rather than
  # semi-joining. `eager_load` and `includes` are not included, so the
  # associations they load are not narrowed by the filter.
  def filter_joined_associations
    ActiveRecord::PredicateBuilder.joined_association_tree(joins_values + left_outer_joins_values)
  end

  # The joins the filters need under the collections this query joins itself
  # (see PredicateBuilder.joined_collection_filter_joins), split into
  # [association joins for left_outer_joins, SQL/Arel joins for joins].
  # Worked out when the query is built because `joins` can come after
  # `filter`.
  def filter_joined_collection_joins
    left_joins = []
    join_nodes = []
    return [left_joins, join_nodes] if @filters.blank?

    joined = filter_joined_associations
    return [left_joins, join_nodes] if joined.empty?

    @filters.each do |filters|
      ActiveRecord::PredicateBuilder.joined_collection_filter_joins(klass, filters, joined).flatten.each do |j|
        if j.is_a?(String) || j.is_a?(Arel::Nodes::Join)
          join_nodes << j
        elsif j.present?
          left_joins << j
        end
      end
    end
    [left_joins, join_nodes]
  end

end