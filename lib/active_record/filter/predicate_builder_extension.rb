# frozen_string_literal: true

require "active_support/concern"

module ActiveRecord::Filter::PredicateBuilderExtension

  extend ActiveSupport::Concern

  include ActiveRecord::Filter::RangeHelper

  class_methods do
    # A Sunstone model (https://github.com/malomalo/sunstone) is queried over
    # HTTP. Its Arel visitor turns joined predicates back into a nested filter
    # for the remote API, so its collection filters keep the plain join.
    def sunstone?(klass)
      klass.respond_to?(:sunstone?) && klass.sunstone?
    end

    # Collection associations (has_many, habtm, has_many :through) are matched
    # with a semi-join (`key IN (subquery)`) rather than a JOIN, because a JOIN
    # returns the parent once per matching associated row. `filter` joins them
    # anyway (build_filter_joins) when:
    #
    # * the owner is a Sunstone model, or
    # * the owner has a composite primary key (the subquery selects a single
    #   key; see https://github.com/malomalo/activerecord-filter/issues/39).
    #   Presence (nil/true/false) is not joined and raises.
    #
    # expand_filter_for_relationship makes the same checks for the predicate.
    # A collection the query joins itself is filtered on that join too, but
    # that is only known when the query is built (see joined_association_tree).
    def collection_join_form?(klass, reflection)
      reflection.collection? && (sunstone?(klass) || !klass.primary_key.is_a?(String))
    end

    # nil/true/false ask whether the association has any rows rather than
    # filtering the rows it has.
    def presence_value?(value)
      value.nil? || value == true || value == false || value == 'true' || value == 'false'
    end

    # `key` names the join table of one of klass's has_and_belongs_to_many
    # associations, and the filter starts with that association's
    # association_foreign_key (`addresses_buildings: {address_id: 1}`). Returns
    # that has_and_belongs_to_many reflection, or nil.
    def join_table_habtm(klass, key, value)
      return unless value.is_a?(Hash)

      klass.reflect_on_all_associations(:has_and_belongs_to_many).find do |r|
        r.join_table == key.to_s && value.keys.first.to_s == r.association_foreign_key.to_s
      end
    end

    # The has_many Rails defines from the owner to the join model of the
    # has_and_belongs_to_many join_table_habtm finds, which is what a filter on
    # the join table is matched through, or nil.
    def join_table_reflection(klass, key, value)
      habtm = join_table_habtm(klass, key, value)
      habtm && klass._reflect_on_association(habtm.name).through_reflection
    end

    # The associations a query joins with `joins`/`left_outer_joins`, as a tree
    # of names: `joins(:photos).left_outer_joins(photos: :comments)` is
    # `{photos: {comments: {}}}`. A collection filter at one of these paths
    # puts its conditions on that join instead of semi-joining. SQL strings
    # and Arel join nodes are not association names and are ignored.
    def joined_association_tree(values)
      values.each_with_object({}) { |v, tree| add_joined_associations(tree, v, true) }
    end

    def add_joined_associations(tree, value, top = false)
      case value
      when Symbol
        tree[value] ||= {}
      when String
        # At the top level a String is a SQL join; inside a Hash it is a name.
        tree[value.to_sym] ||= {} unless top
      when Array
        value.each { |v| add_joined_associations(tree, v, top) }
      when Hash
        value.each do |k, v|
          next unless k.is_a?(Symbol) || k.is_a?(String)
          add_joined_associations(tree[k.to_sym] ||= {}, v)
        end
      end
    end

    # Whether filtering `klass` by `filters` uses a `filter_on` that declares
    # `joins:`, at the top level or through a belongs_to/has_one. Such a join is
    # written against whichever table the filter used to be joined from, so the
    # collection subquery can't use it. Collections nested inside are their own
    # subqueries and decide for themselves.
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

    # The joins `filter` adds when it is called: belongs_to and has_one, joins
    # declared by a `filter_on`, and collections in the join form
    # (collection_join_form?). Semi-joined collections add nothing.
    def filter_joins(klass, filters)
      custom = []
      [build_filter_joins(klass, filters, [], custom), custom]
    end

    # The joins a filter needs below collections the query joins itself
    # (`joined`, from joined_association_tree). These are only known when the
    # query is built, as `joins` can come after `filter`. Everything else was
    # already added by filter_joins, so only what is under such a collection
    # is returned: `joins(:photos).filter(photos: {uploader: {name: 'x'}})`
    # needs `{photos: {uploader: []}}`.
    def joined_collection_filter_joins(klass, filters, joined)
      custom = []
      [build_filter_joins(klass, filters, [], custom, joined: joined, emit: false), custom]
    end

    # joined: the part of joined_association_tree at this level, or nil.
    # emit: whether to return the joins at this level. When false only joins
    # under a collection in `joined` are returned (with the path to them).
    def build_filter_joins(klass, filters, relations=[], custom=[], joined: nil, emit: true)
      if filters.is_a?(Array)
        filters.each { |f| build_filter_joins(klass, f, relations, custom, joined: joined, emit: emit) }
      elsif filters.is_a?(Hash)
        filters.each do |key, value|
          if klass.filters.has_key?(key.to_sym)
            add_custom_filter_joins(klass.filters.dig(key.to_sym, :joins), value, relations, custom) if emit
          elsif reflection = klass._reflections[key.to_sym]
            if reflection.collection? && !collection_join_form?(klass, reflection)
              # Semi-joined; its subquery joins what it needs. If the query
              # joins it, the filter goes on that join, so what the filter
              # needs under it is joined too.
              if (sub = joined && joined[reflection.name])
                build_association_filter_joins(reflection, value, relations, custom, joined: sub, emit: true)
              end
            else
              build_association_filter_joins(reflection, value, relations, custom, joined: joined && joined[reflection.name], emit: emit)
            end
          elsif !klass.columns_hash.has_key?(key.to_s) && key.to_s.end_with?('_ids') && reflection = klass._reflections[key.to_s.gsub(/_ids$/, 's').to_sym]
            # `_ids` filters are built as {id: value}, so a collection is
            # semi-joined, or uses the query's own join.
            if emit && (!reflection.collection? || collection_join_form?(klass, reflection))
              relations << reflection.name
            end
          elsif reflection = join_table_reflection(klass, key, value)
            # A filter on the join table is a filter on the has_many to the join
            # model, so it is semi-joined like any other collection.
            if emit && collection_join_form?(klass, reflection)
              relations << { reflection.name => build_filter_joins(reflection.klass, value) }
            end
          end
        end
      end

      relations
    end

    def add_custom_filter_joins(js, value, relations, custom)
      js = js.call(value) if js.is_a?(Proc)

      Array.wrap(js).compact.each do |j|
        if j.is_a?(String)
          custom << j
        else
          relations << j
        end
      end
    end

    # The joins for a filter nested under an association. A polymorphic
    # belongs_to below it is a list of Arel joins, which can't sit inside an
    # association Hash, so those go with the custom joins.
    def nested_association_filter_joins(klass, value, custom, joined:, emit:)
      sub = build_filter_joins(klass, value, [], custom, joined: joined, emit: emit)
      nodes, sub = sub.partition { |j| j.is_a?(Array) }
      custom.concat(nodes.flatten)
      sub
    end

    def build_association_filter_joins(reflection, value, relations, custom, joined:, emit:)
      if value.is_a?(Hash)
        if reflection.polymorphic?
          # Never joined by the query itself (Rails can't), so nothing is reused
          # below it.
          return unless emit

          value = value.dup
          join_klass = value.delete(:as).safe_constantize
          right_table = join_klass.arel_table
          left_table = reflection.active_record.arel_table

          on = right_table[join_klass.primary_key].
            eq(left_table[reflection.foreign_key]).
            and(left_table[reflection.foreign_type].eq(join_klass.name))

          cross_boundry_joins = join_klass.left_outer_joins(ActiveRecord::PredicateBuilder.filter_joins(join_klass, value).flatten).send(:build_joins, [])

          relations << [
            left_table.join(right_table, Arel::Nodes::OuterJoin).on(on).join_sources,
            cross_boundry_joins
          ]
        else
          sub = nested_association_filter_joins(reflection.klass, value, custom, joined: joined, emit: emit)
          relations << { reflection.name => sub } if emit || sub.present?
        end
      elsif value.is_a?(Array)
        value.each do |v|
          sub = nested_association_filter_joins(reflection.klass, v, custom, joined: joined, emit: emit)
          relations << { reflection.name => sub } if emit || sub.present?
        end
      elsif emit && !presence_value?(value)
        relations << reflection.name
      end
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
      elsif habtm = self.class.join_table_habtm(klass, key, value)
        # `addresses_buildings: {address_id: 1}` reads only the join table:
        #   buildings.id IN (SELECT addresses_buildings.building_id FROM addresses_buildings WHERE ...)
        # If the query joins the association (`joins(:addresses)`), that join
        # includes the join table, and the condition goes on it.
        relation = klass._reflect_on_association(habtm.name).through_reflection
        joined = alias_tracker.filter_joined?(relation_trail + [relation.name]) || alias_tracker.filter_joined?(relation_trail + [habtm.name])
        expand_filter_for_relationship(relation, value, relation_trail, alias_tracker, joined: joined)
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

  # joined: whether the query joins this association itself. Worked out from
  # the alias tracker unless the caller already knows.
  def expand_filter_for_relationship(relation, value, relation_trail, alias_tracker, joined: nil)
    owner = table.send(:klass)
    sunstone = self.class.sunstone?(owner)

    case relation.macro
    when :has_many
      counter_cache_column_name = (relation.counter_cache_column || "#{relation.plural_name}_count").to_s
      if sunstone
        # Unchanged for Sunstone, which is sent the join form (see sunstone?).
        if value == true || value == 'true'
          if owner.column_names.include?(counter_cache_column_name)
            return table.arel_table[counter_cache_column_name.to_sym].gt(0)
          else
            raise "Not Supported: #{relation.name}"
          end
        elsif value == false || value == 'false'
          if owner.column_names.include?(counter_cache_column_name)
            return table.arel_table[counter_cache_column_name.to_sym].eq(0)
          else
            raise "Not Supported: #{relation.name}"
          end
        end
      elsif owner.column_names.include?(counter_cache_column_name)
        # A counter cache answers presence without a subquery.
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

    if relation.collection? && !sunstone
      presence = self.class.presence_value?(value)
      joined = alias_tracker.filter_joined?(relation_trail + [relation.name]) if joined.nil?

      if joined
        # The query joins the association itself (`joins(:photos)`), so the
        # condition goes on that join and narrows the rows it returns, as it
        # did before collections were semi-joined. Presence is whether the
        # joined row exists.
        if presence
          associated_pk = relation.klass.primary_key
          unless associated_pk.is_a?(String)
            raise ActiveRecord::UnkownFilterError.new("Unsupported filter on #{owner}##{relation.name}: presence on an association with a composite primary key.")
          end
          value = { associated_pk => (value == true || value == 'true') ? true : nil }
        end
      elsif !owner.primary_key.is_a?(String)
        # A composite-key owner keeps the plain join filter_joins added for it.
        # TODO: https://github.com/malomalo/activerecord-filter/issues/39
        if presence
          raise ActiveRecord::UnkownFilterError.new(
            "Unsupported filter on #{owner}##{relation.name}: presence (nil/true/false) on a collection " \
            "of a model with a composite primary key is not supported yet " \
            "(https://github.com/malomalo/activerecord-filter/issues/39)."
          )
        end
      elsif presence
        return expand_filter_for_collection_presence(relation, value == true || value == 'true')
      else
        return expand_filter_for_collection(relation, value)
      end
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
  # The filter runs against the associated class and selects the column that
  # points back at the owner, so the owner table is not read a second time:
  #
  #   accounts.id IN (SELECT photos.account_id FROM photos WHERE photos.format = 'jpg')
  def expand_filter_for_collection(relation, value)
    owner_key, subquery, _ = collection_subquery(relation, value)
    table.arel_table[owner_key].in(subquery.arel)
  end

  # The subquery: the filter (nil for a presence check) run against the
  # associated class, selecting the key that points back at the owner.
  # Returns [owner key column, subquery relation, selected column name].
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
  # outer `IN`. Every row in the subquery is a real associated row.
  #
  # The owner is the class being filtered, not the class that declared the
  # association, which can be an abstract parent.
  #
  # Anything else raises ActiveRecord::UnkownFilterError (see
  # unsupported_collection_filter!): nested :through chains and `source_type:`,
  # composite keys, a scope that joins or eager loads, a filter that uses a
  # `filter_on` with `joins:`, and a :through whose target and through tables
  # are the same table or whose filter would join the through table again. An
  # association scope that takes the owner as an argument raises Rails'
  # ArgumentError, as joining it does.
  def collection_subquery(relation, value)
    owner = table.send(:klass)
    # HABTM is a has_many :through an anonymous join model; that is the
    # reflection Rails joins with.
    reflection = relation.macro == :has_and_belongs_to_many ? owner._reflect_on_association(relation.name) : relation
    unsupported_collection_filter!(relation, 'its join reflection was not found') unless reflection

    chain = reflection.chain
    unless chain.size == 1 || chain.size == 2
      unsupported_collection_filter!(relation, 'it is a has_many :through another :through')
    end
    if chain.any? { |r| r.is_a?(ActiveRecord::Reflection::PolymorphicReflection) }
      unsupported_collection_filter!(relation, 'it is a has_many :through with source_type:')
    end
    if reflection.constraints.any? { |s| s.arity > 0 }
      # Rails' own error for joining a scope that takes the owner.
      chain.each { |r| r.check_eager_loadable! if r.respond_to?(:check_eager_loadable!) }
      raise ArgumentError, "The association scope '#{relation.name}' is instance dependent (the scope block takes an argument)."
    end
    unless chain.all? { |r| r.join_primary_key.is_a?(String) && r.join_foreign_key.is_a?(String) }
      unsupported_collection_filter!(relation, 'it uses a composite key')
    end

    target = reflection.klass
    if (value.is_a?(Hash) || value.is_a?(Array)) && value.empty?
      raise ActiveRecord::UnkownFilterError.new("Empty filter for #{owner}##{relation.name}.")
    end
    if !value.nil? && self.class.filter_uses_custom_joins?(target, value)
      unsupported_collection_filter!(relation, 'the filter uses a filter_on declared with joins:')
    end

    # The first hop from the owner: the child of a has_many, the through table
    # of a HABTM or :through.
    first = chain.last
    first_table = first.klass.arel_table
    # The subquery is a relation on the target, which already carries the
    # target's STI type condition.
    first_scope = association_join_scope(first, first_table, owner, type_condition: chain.size != 1)
    unless first_scope
      unsupported_collection_filter!(relation, "the scope on #{first.klass.table_name} joins, eager loads or sets from")
    end

    if chain.size == 1
      subquery = target.unscoped.select(first_table[first.join_primary_key])
      subquery.where!(first_scope.where_clause.ast) unless first_scope.where_clause.empty?
    else
      last = chain.first
      target_table = target.arel_table
      if target_table.name == first_table.name
        unsupported_collection_filter!(relation, "its target and through association use the same table (#{target_table.name})")
      end

      target_scope = association_join_scope(last, target_table, first.klass, type_condition: false)
      unless target_scope
        unsupported_collection_filter!(relation, "the scope on #{target_table.name} joins, eager loads or sets from")
      end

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
    # so under an alias), a predicate could land on the wrong one.
    if chain.size == 2
      joined = subquery.arel.join_sources.map do |join|
        case join.left
        when Arel::Table then join.left.name
        when Arel::Nodes::TableAlias then join.left.relation.respond_to?(:name) ? join.left.relation.name : :unknown
        else :unknown
        end
      end
      if joined.include?(:unknown) || joined.count(first_table.name) != 1
        unsupported_collection_filter!(relation, "the filter joins the through table #{first_table.name} again")
      end
    end

    [first.join_foreign_key, subquery, first.join_primary_key]
  end

  # TODO: support these cases in the subquery. Until then they raise rather
  # than fall back to a join, which would return the parent once per match.
  def unsupported_collection_filter!(relation, reason)
    owner = table.send(:klass)
    raise ActiveRecord::UnkownFilterError.new(
      "Unsupported filter on #{owner}##{relation.name}: #{reason}. Collection filters " \
      "are matched with a subquery, which does not support this yet. To filter on a " \
      "join instead, join the association in the query (joins or left_outer_joins, " \
      "at the same path as in the filter)."
    )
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
    owner_key, subquery, column = collection_subquery(relation, nil)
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