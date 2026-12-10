# frozen_string_literal: true

require "active_support/concern"

module ActiveRecord::Filter::PredicateBuilderExtension

  extend ActiveSupport::Concern

  include ActiveRecord::Filter::RangeHelper

  # :nodoc:
  # Internal. Set on the root builder of a semi-join subquery only (see
  # expand_filter_for_collection). Child builders never inherit it.
  attr_accessor :inline_collection_joins

  class_methods do
    # Collection associations (has_many, habtm, has_many :through) are matched
    # with a semi-join (`pk IN (subquery)`) rather than a JOIN, because a JOIN
    # returns the parent once per matching associated row. Both the join side
    # (build_filter_joins) and the predicate side (expand_filter_for_relationship)
    # ask this one question so they always agree on whether a join exists.
    #
    # Returns :semi to filter the associated rows, :presence to ask whether there
    # are any (nil/true/false), or nil to use a plain join: not a collection, or
    # an owner with a composite primary key (the subquery selects a single key).
    def collection_filter_mode(reflection, value)
      return unless reflection.collection? && reflection.active_record.primary_key.is_a?(String)

      presence_value?(value) ? :presence : :semi
    end

    # nil/true/false ask whether the association has any rows rather than
    # filtering the rows it has.
    def presence_value?(value)
      value.nil? || value == true || value == false || value == 'true' || value == 'false'
    end

    # `key` names the join table of one of klass's has_and_belongs_to_many
    # associations, and the filter starts with that association's
    # association_foreign_key (`addresses_buildings: {address_id: 1}`). Returns
    # the has_many Rails defines from the owner to the HABTM's anonymous join
    # model, which is what the filter is matched through, or nil.
    def join_table_reflection(klass, key, value)
      return unless value.is_a?(Hash)

      habtm = klass.reflect_on_all_associations(:has_and_belongs_to_many).find do |r|
        r.join_table == key.to_s && value.keys.first.to_s == r.association_foreign_key.to_s
      end
      habtm && klass._reflect_on_association(habtm.name).through_reflection
    end

    # Whether filtering `klass` by `filters` uses a `filter_on` that declares
    # `joins:`, at the top level or through a belongs_to/has_one. Such a join is
    # written against whichever table the filter used to be joined from, so the
    # child-side collection subquery does not use it. Collections nested inside
    # are their own subqueries and decide for themselves.
    def filter_uses_custom_joins?(klass, filters)
      if filters.is_a?(Array)
        filters.any? { |f| filter_uses_custom_joins?(klass, f) }
      elsif filters.is_a?(Hash)
        filters.any? do |key, value|
          if (custom = klass.filters[key])
            !custom[:joins].nil?
          elsif (reflection = klass._reflections[key.to_sym]) && !reflection.collection? && (value.is_a?(Hash) || value.is_a?(Array))
            if reflection.polymorphic?
              as = value.is_a?(Hash) && (value[:as] || value['as'])
              join_klass = as.is_a?(String) ? as.safe_constantize : nil
              # Can't tell which class, so assume the worst.
              join_klass.nil? || filter_uses_custom_joins?(join_klass, value.except(:as, 'as'))
            else
              filter_uses_custom_joins?(reflection.klass, value)
            end
          else
            false
          end
        end
      else
        false
      end
    end

    # inline_collection_joins: join collection associations at the top level
    # instead of semi-joining them. Used only by the semi-join subquery itself,
    # which is where the join belongs.
    def filter_joins(klass, filters, inline_collection_joins: false)
      custom = []
      [build_filter_joins(klass, filters, [], custom, inline_collection_joins), custom]
    end

    def build_filter_joins(klass, filters, relations=[], custom=[], inline_collection_joins=false)
      if filters.is_a?(Array)
        filters.each { |f| build_filter_joins(klass, f, relations, custom, inline_collection_joins) }.compact
      elsif filters.is_a?(Hash)
        filters.each do |key, value|
          if klass.filters.has_key?(key.to_sym)
            js = klass.filters.dig(key.to_sym, :joins)

            if js.is_a?(Array)
              js.each do |j|
                if j.is_a?(String)
                  custom << j
                else
                  relations << j
                end
              end
            elsif js.is_a?(Proc)
              resolved = js.call(value)
              Array(resolved).compact.each do |j|
                if j.is_a?(String)
                  custom << j
                else
                  relations << j
                end
              end
            elsif js
              if js.is_a?(String)
                custom << js
              else
                relations << js
              end
            end
          elsif !inline_collection_joins && (reflection = klass._reflections[key.to_sym]) && collection_filter_mode(reflection, value)
            # Matched by a semi-join subquery (or a presence check); nothing to join.
          elsif reflection = klass._reflections[key.to_sym]
            if value.is_a?(Hash)
              relations << if reflection.polymorphic?
                value = value.dup
                join_klass = value.delete(:as).safe_constantize
                right_table = join_klass.arel_table
                left_table = reflection.active_record.arel_table

                on = right_table[join_klass.primary_key].
                  eq(left_table[reflection.foreign_key]).
                  and(left_table[reflection.foreign_type].eq(join_klass.name))

                cross_boundry_joins = join_klass.left_outer_joins(ActiveRecord::PredicateBuilder.filter_joins(join_klass, value).flatten).send(:build_joins, [])

                [
                  left_table.join(right_table, Arel::Nodes::OuterJoin).on(on).join_sources,
                  cross_boundry_joins
                ]
              else
                {
                  reflection.name => build_filter_joins(reflection.klass, value, [], custom)
                }
              end
            elsif value.is_a?(Array)
              value.each do |v|
                relations << {
                  reflection.name => build_filter_joins(reflection.klass, v, [], custom)
                }
              end
            elsif !presence_value?(value)
              relations << reflection.name
            end
          elsif !klass.columns_hash.has_key?(key.to_s) && key.to_s.end_with?('_ids') && reflection = klass._reflections[key.to_s.gsub(/_ids$/, 's').to_sym]
            # `_ids` filters are built as {id: value}, so they semi-join too.
            relations << reflection.name if inline_collection_joins || !collection_filter_mode(reflection, {id: value})
          elsif reflection = join_table_reflection(klass, key, value)
            # A filter on the join table is a filter on the has_many to the join
            # model, so it is semi-joined like any other collection. The join is
            # only for the owner-side subquery's own top level (and owners with a
            # composite key), where the predicate side joins it as well.
            if inline_collection_joins || !collection_filter_mode(reflection, value)
              relations << { reflection.name => build_filter_joins(reflection.klass, value) }
            end
          else
            {key => value}
          end
        end
      end

      relations
    end
  end
  
  def build_from_filter_hash(attributes, relation_trail, alias_tracker)
    if attributes.is_a?(Array)
      node = build_from_filter_hash(attributes.shift, relation_trail, alias_tracker)

      n = attributes.shift(2)
      while !n.empty?
        n[1] = build_from_filter_hash(n[1], relation_trail, alias_tracker)
        if n[0] == 'AND'
          if node.is_a?(Arel::Nodes::And)
            node.children.push(n[1])
          else
            node = node.and(n[1])
          end
        elsif n[0] == 'OR'
          node = Arel::Nodes::Grouping.new(node).or(Arel::Nodes::Grouping.new(n[1]))
        elsif !n[0].is_a?(String)
          n[0] = build_from_filter_hash(n[0], relation_trail, alias_tracker)
          if node.is_a?(Arel::Nodes::And)
            node.children.push(n[0])
          else
            node = node.and(n[0])
          end
        else
          raise 'lll'
        end
        n = attributes.shift(2)
      end

      node
    elsif attributes.is_a?(Hash)
      expand_from_filter_hash(attributes, relation_trail, alias_tracker)
    else
      expand_from_filter_hash({id: attributes}, relation_trail, alias_tracker)
    end
  end

  def expand_from_filter_hash(attributes, relation_trail, alias_tracker)
    klass = table.send(:klass)

    children = attributes.flat_map do |key, value|
      if custom_filter = klass.filters[key]
        self.instance_exec(klass, table, key, value, relation_trail, alias_tracker, &custom_filter[:block])
      elsif column = klass.columns_hash[key.to_s] || klass.columns_hash[key.to_s.split('.').first]
        expand_filter_for_column(key, column, value, relation_trail)
      elsif relation = klass.reflect_on_association(key)
        expand_filter_for_relationship(relation, value, relation_trail, alias_tracker)
      elsif key.to_s.end_with?('_ids') && relation = klass.reflect_on_association(key.to_s.gsub(/_ids$/, 's'))
        expand_filter_for_relationship(relation, {id: value}, relation_trail, alias_tracker)
      elsif relation = self.class.join_table_reflection(klass, key, value)
        # `addresses_buildings: {address_id: 1}` reads only the join table:
        #   buildings.id IN (SELECT addresses_buildings.building_id FROM addresses_buildings WHERE ...)
        expand_filter_for_relationship(relation, value, relation_trail, alias_tracker)
      else
        raise ActiveRecord::UnkownFilterError.new("Unkown filter \"#{key}\" for #{klass}.")
      end
    end

    children.compact!
    if children.size > 1
      Arel::Nodes::And.new(children)
    else
      children.first
    end
  end

  def expand_filter_for_column(key, column, value, relation_trail)
    attribute = table.arel_table[column.name]
    relation_trail.each do |rt|
      attribute = Arel::Attributes::Relation.new(attribute, rt)
    end

    if column.type == :json || column.type == :jsonb
      names = key.to_s.split('.')
      names.shift
      attribute = attribute.dig(names)
    elsif column.type == :geometry
      value = if value.is_a?(Hash)
        value.transform_values { |v| geometry_from_value(v) }
      else
        geometry_from_value(value)
      end
    end
    
    if value.is_a?(Hash)
      nodes = value.map do |subkey, subvalue|
        expand_filter_for_arel_attribute(column, attribute, subkey, subvalue)
      end
      nodes.inject { |c, n| c.nil? ? n : c.and(n) }
    elsif value == nil
      attribute.eq(nil)
    elsif value == true || value == 'true'
      column.type == :boolean ? attribute.eq(true) : attribute.not_eq(nil)
    elsif value == false || value == 'false'
      column.type == :boolean ? attribute.eq(false) : attribute.eq(nil)
    elsif value.is_a?(Array) && !column.array
      attribute.in(value)
    elsif column.type != :json && column.type != :jsonb
      converted_value = column.array ? Array(value) : value
      attribute.eq(converted_value)
    else
      raise ActiveRecord::UnkownFilterError.new("Unkown type for #{column}. (type #{value.class})")
    end

  end

  # TODO determine if SRID sent and cast to correct SRID
  def geometry_from_value(value)
    if value.is_a?(Array)
      value.map { |g| geometry_from_value(g) }
    elsif value.is_a?(Hash)
      Arel::Nodes::NamedFunction.new('ST_SetSRID', [Arel::Nodes::NamedFunction.new('ST_GeomFromGeoJSON', [Arel::Nodes.build_quoted(JSON.generate(value))]), 4326])
    elsif value[0,1] == "\x00" || value[0,1] == "\x01"
      Arel::Nodes::NamedFunction.new('ST_SetSRID', [Arel::Nodes::NamedFunction.new('ST_GeomFromEWKB', [Arel::Nodes::BinaryValue.new(value)]), 4326])
    elsif value[0,4] =~ /[0-9a-fA-F]{4}/
      Arel::Nodes::NamedFunction.new('ST_SetSRID', [Arel::Nodes::NamedFunction.new('ST_GeomFromEWKB', [Arel::Nodes::HexEncodedBinaryValue.new(value)]), 4326])
    else
      Arel::Nodes::NamedFunction.new('ST_SetSRID', [Arel::Nodes::NamedFunction.new('ST_GeomFromText', [Arel::Nodes.build_quoted(value)]), 4326])
    end
  end
  
  def expand_filter_for_arel_attribute(column, attribute, key, value)
    case key.to_sym
    when :contains
      if column.type == :geometry
        Arel::Nodes::NamedFunction.new('ST_Contains', [attribute, value])
      elsif range_column?(column)
        attribute.contains(range_from_value(column, value))
      else
        attribute.contains(Arel::Nodes::Casted.new(column.array ? Array(value) : value, attribute))
      end
    when :contained_by
      if range_column?(column)
        attribute.contained_by(range_from_value(column, value))
      else
        attribute.contained_by(Arel::Nodes::Casted.new(column.array ? Array(value) : value, attribute))
      end
    when :equal_to, :eq
      if column.type == :geometry
        Arel::Nodes::NamedFunction.new('ST_Equals', [attribute, value])
      elsif range_column?(column) && value.is_a?(Hash)
        attribute.eq(range_from_hash(column, value))
      else
        attribute.eq(value)
      end
    when :excludes
      attribute.excludes(Arel::Nodes::Casted.new(column.array ? Array(value) : value, attribute))
    when :greater_than, :gt
      attribute.gt(value)
    when :greater_than_or_equal_to, :gteq, :gte
      attribute.gteq(value)
    when :has_key
      attribute.has_key(value)
    when :has_keys
      attribute.has_keys(*Array(value).map { |x| Arel::Nodes.build_quoted(x) })
    when :has_any_key
      attribute.has_any_key(*Array(value).map { |x| Arel::Nodes.build_quoted(x) })
    when :in
      attribute.in(value)
    when :intersects
      attribute.intersects(value)
    when :less_than, :lt
      attribute.lt(value)
    when :less_than_or_equal_to, :lteq, :lte
      attribute.lteq(value)
    when :like
      attribute.matches(value, nil, true)
    when :ilike
      attribute.matches(value, nil, false)
    when :not, :not_equal, :neq
      if range_column?(column) && value.is_a?(Hash)
        attribute.not_eq(range_from_hash(column, value))
      else
        attribute.not_eq(value)
      end
    when :not_in
      attribute.not_in(value)
    when :overlaps
      if column.type == :geometry
        attribute.overlaps(value)
      elsif range_column?(column)
        attribute.overlaps(range_from_value(column, value))
      else
        attribute.overlaps(Arel::Nodes::Casted.new(column.array ? Array(value) : value, attribute))
      end
    # PostgreSQL has no `!&&`, so this is the :overlaps node negated with Arel's
    # own #not. There is no not_overlaps predication to call.
    when :not_overlaps
      if column.type == :geometry
        attribute.overlaps(value).not
      elsif range_column?(column)
        attribute.overlaps(range_from_value(column, value)).not
      else
        attribute.overlaps(Arel::Nodes::Casted.new(column.array ? Array(value) : value, attribute)).not
      end
    # PostgreSQL's positional range operators. Unlike contains/overlaps these
    # only mean something between two ranges, so there is no non-range arm —
    # asking for one on any other column is the same mistake as an unknown
    # predicate.
    when *RANGE_POSITION_PREDICATES.keys
      unless range_column?(column)
        raise "Not Supported: #{key.to_sym} on column \"#{column.name}\" of type #{column.type}"
      end

      attribute.public_send(RANGE_POSITION_PREDICATES.fetch(key.to_sym), range_from_value(column, value))
    when :ts_match
      if value.is_a?(Array)
        attribute.ts_query(*value)
      else
        attribute.ts_query(value)
      end
    when :within
      attribute.within(Arel::Nodes.build_quoted(value))
    else
      raise "Not Supported: #{key.to_sym} on column \"#{column.name}\" of type #{column.type}"
    end
  end

  def expand_filter_for_relationship(relation, value, relation_trail, alias_tracker)
    case relation.macro
    when :has_many
      # A counter cache answers presence without a subquery. Without one, fall
      # through to the semi-join below.
      counter_cache_column_name = (relation.counter_cache_column || "#{relation.plural_name}_count").to_s
      if relation.active_record.column_names.include?(counter_cache_column_name)
        if value == true || value == 'true'
          return table.arel_table[counter_cache_column_name.to_sym].gt(0)
        elsif value == false || value == 'false' || value.nil?
          return table.arel_table[counter_cache_column_name.to_sym].eq(0)
        end
      end

    when :belongs_to
      if value == true || value == 'true'
        return table.arel_table[relation.foreign_key].not_eq(nil)
      elsif value == false || value == 'false' || value.nil?
        return table.arel_table[relation.foreign_key].eq(nil)
      end
    end

    case inline_collection_joins ? nil : self.class.collection_filter_mode(relation, value)
    when :semi
      return expand_filter_for_collection(relation, value)
    when :presence
      return expand_filter_for_collection_presence(relation, value == true || value == 'true')
    end

    if relation.polymorphic?
      value = value.dup
      klass = value.delete(:as).safe_constantize

      builder = new_predicate_builder_extension(
        klass,          
        alias_tracker.aliased_table_for_relation(relation_trail + ["#{klass.table_name}_as_#{relation.name}"], klass.arel_table) { klass.arel_table.name },
        relation
      )
      builder.build_from_filter_hash(value, relation_trail + ["#{klass.table_name}_as_#{relation.name}"], alias_tracker)
    else
      builder = new_predicate_builder_extension(
        relation.klass,
        alias_tracker.aliased_table_for_relation(relation_trail + [relation.name], relation.klass.arel_table) { relation.alias_candidate(table.arel_table.name || relation.klass.arel_table) },
        relation
      )
      builder.build_from_filter_hash(value, relation_trail + [relation.name], alias_tracker)
    end

  end

  # owner.<key> IN (SELECT <column pointing at the owner> FROM <associated rows> WHERE <filter>)
  #
  # There are two ways to build the subquery. They match the same rows.
  #
  # The child side (child_side_subquery) runs the filter against the associated
  # class and selects the column that points back at the owner, so the owner
  # table is not read a second time:
  #
  #   accounts.id IN (SELECT photos.account_id FROM photos WHERE photos.format = 'jpg')
  #
  # The owner side (collection_subquery) runs the filter against an unscoped
  # owner relation with the association LEFT JOINed inside it. It is the
  # fallback for associations the child side does not handle.
  def expand_filter_for_collection(relation, value)
    if (child_side = child_side_subquery(relation, value))
      owner_key, subquery, _ = child_side
      table.arel_table[owner_key].in(subquery.arel)
    else
      pk = relation.active_record.primary_key
      table.arel_table[pk].in(collection_subquery(relation, value).arel)
    end
  end

  # The owner-side subquery, used when child_side_subquery returns nil.
  #
  # The association is LEFT JOINed inside the subquery (an INNER JOIN would break
  # OR across associations), so an owner with no associated rows still produces
  # one all-NULL row. A predicate that is true of NULLs (`path: nil`, a nested
  # `parents: false`) would match it, so unless the filter already asks for it, the
  # associated primary key must be present: the filter matches an existing row.
  def collection_subquery(relation, value, require_row: true)
    owner = relation.active_record
    filters = { relation.name => value }
    associated_pk = relation.klass.primary_key
    if require_row && associated_pk.is_a?(String)
      filters = [filters, 'AND', { relation.name => { associated_pk => true } }]
    end

    owner.unscoped.select(owner.arel_table[owner.primary_key]).filter_with_inline_collection_joins!(filters)
  end

  # The child-side subquery: the filter (nil for a presence check) run against
  # the associated class, selecting the key that points back at the owner.
  # Returns [owner key column, subquery relation, selected column name], or nil
  # when the association is not one it handles, in which case the caller uses
  # the owner-side subquery.
  #
  # Handled:
  #
  # * has_many (including `as:`, `primary_key:`, `foreign_key:`):
  #     SELECT photos.account_id FROM photos WHERE <filter>
  # * has_and_belongs_to_many, and has_many :through with a single through
  #   association: the target joined to the through table, selecting the
  #   through table's key back to the owner:
  #     SELECT properties_regions.region_id FROM properties
  #     INNER JOIN properties_regions ON properties.id = properties_regions.property_id
  #     WHERE <filter>
  #
  # The conditions the association's join would carry (its scope, the
  # associated class's default scope, its STI type, the `as:` type) are built
  # with the same reflection calls as Rails' join_scope; only the condition
  # that ties the first table to the owner is left out, because it becomes the
  # outer `IN`. Every row in the subquery is a real associated row, so the
  # NULL-row guard collection_subquery needs does not apply.
  #
  # Not handled, falls back: nested :through chains and `source_type:`, an
  # association scope that takes the owner as an argument, composite keys, a
  # scope that joins or eager loads, a filter that uses a `filter_on` with
  # `joins:`, and a :through whose target and through tables are the same table
  # or whose filter would join the through table again.
  def child_side_subquery(relation, value)
    owner = relation.active_record
    # HABTM is a has_many :through an anonymous join model; that is the
    # reflection Rails joins with.
    reflection = relation.macro == :has_and_belongs_to_many ? owner._reflect_on_association(relation.name) : relation
    return unless reflection

    chain = reflection.chain
    return unless chain.size == 1 || chain.size == 2
    return if chain.any? { |r| r.is_a?(ActiveRecord::Reflection::PolymorphicReflection) }
    return if reflection.constraints.any? { |s| s.arity > 0 }
    return unless chain.all? { |r| r.join_primary_key.is_a?(String) && r.join_foreign_key.is_a?(String) }

    target = reflection.klass
    # An empty Hash/Array builds no condition; leave it to the owner side, which
    # handles it as it always has.
    return if (value.is_a?(Hash) || value.is_a?(Array)) && value.empty?
    return if !value.nil? && self.class.filter_uses_custom_joins?(target, value)

    # The first hop from the owner: the child of a has_many, the through table
    # of a HABTM or :through.
    first = chain.last
    first_table = first.klass.arel_table
    # The subquery is a relation on the target, which already carries the
    # target's STI type condition.
    first_scope = association_join_scope(first, first_table, owner, type_condition: chain.size != 1)
    return unless first_scope

    if chain.size == 1
      subquery = target.unscoped.select(first_table[first.join_primary_key])
      subquery.where!(first_scope.where_clause.ast) unless first_scope.where_clause.empty?
    else
      last = chain.first
      target_table = target.arel_table
      return if target_table.name == first_table.name

      target_scope = association_join_scope(last, target_table, first.klass, type_condition: false)
      return unless target_scope

      on = target_table[last.join_primary_key].eq(first_table[last.join_foreign_key])
      on = on.and(first_scope.where_clause.ast) unless first_scope.where_clause.empty?
      subquery = target.unscoped.select(first_table[first.join_primary_key]).
        joins(target_table.join(first_table, Arel::Nodes::InnerJoin).on(on).join_sources)
      subquery.where!(target_scope.where_clause.ast) unless target_scope.where_clause.empty?
    end

    unless value.nil?
      # A bare value (`photos: 1`) means the associated id, as in build_from_filter_hash.
      subquery.filter!(value.is_a?(Hash) || value.is_a?(Array) ? value : { id: value })
    end

    # The through table is joined under its own name, which the filter's
    # predicates do not know about. If the filter joins that table again (and
    # so under an alias), give up rather than risk a predicate on the wrong one.
    if chain.size == 2
      joined = subquery.arel.join_sources.map do |join|
        case join.left
        when Arel::Table then join.left.name
        when Arel::Nodes::TableAlias then join.left.relation.respond_to?(:name) ? join.left.relation.name : :unknown
        else :unknown
        end
      end
      return if joined.include?(:unknown) || joined.count(first_table.name) != 1
    end

    [first.join_foreign_key, subquery, first.join_primary_key]
  end

  # The conditions Rails' Reflection#join_scope puts on `table` when it joins
  # `reflection` from `foreign_klass`, without the key condition that ties it to
  # the foreign table: the association's scope, the class's default scope, the
  # polymorphic `as:` type, and (unless the caller already has it) the STI type.
  # nil if the scope does anything other than add conditions (joins, eager
  # loading).
  def association_join_scope(reflection, table, foreign_klass, type_condition: true)
    klass = reflection.klass
    predicate_builder = klass.predicate_builder.with(ActiveRecord::TableMetadata.new(klass, table))
    scope = reflection.klass_join_scope(table, predicate_builder)
    scope.where!(reflection.type => foreign_klass.polymorphic_name) if reflection.type
    reflection.join_scopes(table, predicate_builder).inject(scope, &:merge!)
    scope.where!(klass.send(:type_condition, table)) if type_condition && klass.finder_needs_type_condition?

    return if [scope.joins_values, scope.left_outer_joins_values, scope.includes_values, scope.eager_load_values].any?(&:present?)
    return unless scope.from_clause.empty?

    scope
  end

  # Presence of a collection. "Has at least one" is `owner.key IN (<subquery>)`
  # with no filter.
  #
  # "Has none" is written NOT EXISTS over that subquery as a derived table, not
  # NOT (key IN (...)): PostgreSQL never turns NOT IN into an anti-join, and when
  # the subquery (one row per associated row) is too big to hash it re-scans it
  # for every owner row, which is quadratic. NOT EXISTS plans as an anti-join.
  # The derived table keeps the subquery's own table names out of the
  # correlation, so a self-referential or aliased owner is still referenced
  # correctly.
  def expand_filter_for_collection_presence(relation, present)
    if (child_side = child_side_subquery(relation, nil))
      owner_key, subquery, column = child_side
    else
      associated_pk = relation.klass.primary_key
      raise "Not Supported: #{relation.name}" unless associated_pk.is_a?(String)

      owner_key = column = relation.active_record.primary_key
      subquery = collection_subquery(relation, { associated_pk => true }, require_row: false)
    end
    return table.arel_table[owner_key].in(subquery.arel) if present

    matches = subquery.arel.as('collection_matches')
    Arel::SelectManager.new.from(matches).project(Arel.sql('1')).
      where(matches[column].eq(table.arel_table[owner_key])).exists.not
  end

  if ActiveRecord.version >= "8.1"
    def new_predicate_builder_extension(a,b,c)
      self.class.new(ActiveRecord::TableMetadata.new(a, b))
    end
  else
    def new_predicate_builder_extension(a,b,c)
      self.class.new(ActiveRecord::TableMetadata.new(a, b, c))
    end
  end
end