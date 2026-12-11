# frozen_string_literal: true

module ActiveRecord::Filter::AliasTrackerExtension

  # The associations the query joins itself, from
  # ActiveRecord::PredicateBuilder.joined_association_tree.
  attr_writer :filter_joined_associations

  def initialize(*, **)
    super
    @relation_trail = {}
  end
  
  def aliased_table_for_relation(trail, arel_table, &block)
    @relation_trail[trail] ||= aliased_table_for(arel_table, &block)
  end

  # Whether the query joins the association at this path of association names
  # (`[:photos, :comments]`).
  def filter_joined?(trail)
    node = @filter_joined_associations
    trail.each do |name|
      return false unless node.is_a?(Hash) && name.is_a?(Symbol)
      node = node[name]
    end
    !node.nil?
  end
  
end
