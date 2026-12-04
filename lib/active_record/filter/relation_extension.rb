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

  # :nodoc:
  # Internal, not part of the public API. Mutates this relation (hence the bang)
  # and is only meant for the throwaway relation that expand_filter_for_collection
  # builds for the semi-join subquery: it joins the association at the top level of
  # that relation instead of semi-joining it, which would recurse forever.
  def filter_with_inline_collection_joins!(filters)
    @inline_collection_joins = true
    filter!(filters)
  end

  def filter!(filters)
    js = ActiveRecord::PredicateBuilder.filter_joins(klass, filters, inline_collection_joins: !!@inline_collection_joins)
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
    @filter_clause_factory ||= begin
      builder = predicate_builder
      if @inline_collection_joins
        builder = builder.dup
        builder.inline_collection_joins = true
      end
      ActiveRecord::Filter::FilterClauseFactory.new(klass, builder)
    end
  end

  if ActiveRecord.version >= "8.1"
    def build_arel(aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(model.connection_pool, table.name, [])
      build_filters(arel, my_alias_tracker)
      arel
    end
  elsif ActiveRecord.version >= "7.2"
    def build_arel(connection, aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(model.connection_pool, table.name, [])
      build_filters(arel, my_alias_tracker)
      arel
    end
  else
    def build_arel(aliases = nil)
      arel = super
      my_alias_tracker = ActiveRecord::Associations::AliasTracker.create(connection, table.name, [])
      build_filters(arel, my_alias_tracker)
      arel
    end
  end
  
  def build_filters(manager, alias_tracker)
    @filters.each do |filters|
      manager.where(filter_clause_factory.build(filters, alias_tracker).ast)
    end
  end

end