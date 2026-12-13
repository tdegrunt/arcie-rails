module Arcie
  module Rails
    # One importer of a model, as an +arcie_importable+ declaration describes it: a model
    # has a default one (without a name) and as many named ones as it declares, as one for
    # its own CSV format and one for another system's export.
    class Definition
      # @return [Class] The model imported into
      attr_reader :model
      # @return [Symbol, nil] The importer's name, nil for the model's default one
      attr_reader :name
      # @return [Hash] {Arcie::Importer} options
      attr_reader :options
      # @return [Proc, nil] Relation to import into and export from, evaluated on the model
      attr_reader :scope
      # @return [Proc, nil] Called after an import with the ids it inserted and updated
      attr_reader :after_import
      # @return [Proc, nil] Relation of the records an import can go into, its targets (+-> { Account.all }+)
      attr_reader :target_scope

      def initialize(model, name: nil, options: {}, scope: nil, label: nil, after_import: nil, target_scope: nil)
        @model = model
        @name = name&.to_sym
        @options = options
        @scope = scope
        @label = label
        @after_import = after_import
        @target_scope = target_scope
      end

      # A copy with other attributes, as to try other options in a test.
      #
      # @return [Definition]
      def with(**attributes)
        self.class.new(model, name: name, options: options, scope: scope, label: @label, after_import: after_import, target_scope: target_scope, **attributes)
      end

      # URL-safe identifier, used in routes and stored on imports: the model's param key, and
      # a named importer's name after a dash, which a model's param key can't contain.
      #
      # @return [String]
      def key
        [model.model_name.param_key, name].compact.join("-")
      end

      # Name shown in the UI: the declared label, called when it's a Proc (as to translate it), or
      # the plural human model name, and a named importer's name in parentheses after it.
      #
      # @return [String]
      def label
        return @label.respond_to?(:call) ? @label.call : @label if @label

        # human(count:) only pluralizes when the app has a translation for the model
        plural = model.model_name.human(count: 2)
        plural = plural.pluralize if plural == model.model_name.human
        name ? "#{plural} (#{name.to_s.humanize})" : plural
      end

      # Whether an import goes into one record, its target, as a list's subscribers into that list.
      #
      # @return [Boolean]
      def target?
        !target_scope.nil?
      end

      # The class of the targets, as to find them by id and to know what to offer to choose from.
      #
      # @return [Class]
      def target_class
        target_scope.call.model
      end

      # Builds an importer with the declared options.
      #
      # @param scope [ActiveRecord::Relation, nil] Overrides the declared scope
      # @param target [ActiveRecord::Base, nil] The record imported into: given to a scope that
      #   takes a parameter (+->(account) { account.locations }+), which can't be known without it
      # @return [Arcie::Importer]
      # @raise [ArgumentError] when the importer has a target but none is given
      def importer(scope = nil, target: nil)
        raise ArgumentError, "#{key} imports into a target" if target? && target.nil?

        scope ||= declared_scope(target)
        Arcie::Importer.new(plain_relation(scope), **options)
      end

      # Calls +after_import+, with the target only when it asks for a +target+ keyword, so an
      # importer without a target (or one that doesn't need it) declares just +inserted:+ and +updated:+.
      #
      # @param inserted [Array] Ids of the inserted records
      # @param updated [Array] Ids of the updated records
      # @param target [ActiveRecord::Base, nil] The record imported into
      # @return [void]
      def call_after_import(inserted:, updated:, target: nil)
        return unless after_import

        if after_import.parameters.any? { |type, name| name == :target || type == :keyrest }
          after_import.call(inserted: inserted, updated: updated, target: target)
        else
          after_import.call(inserted: inserted, updated: updated)
        end
      end

      private

      def declared_scope(target)
        return model.all unless scope

        # A scope with a parameter is given the target, one without is evaluated as it always was
        scope.arity.zero? ? model.instance_exec(&scope) : model.instance_exec(target, &scope)
      end

      # A scope that is an association (+account.locations+) as a plain relation with the same
      # conditions: upserting through the association builds records into it, which Rails 8.2 won't
      def plain_relation(scope)
        # A CollectionProxy gives its relation with +scope+, an AssociationRelation is one
        scope = scope.scope if scope.is_a?(ActiveRecord::Associations::CollectionProxy)
        return scope unless scope.is_a?(ActiveRecord::AssociationRelation)

        scope.klass.all.merge(scope)
      end
    end
  end
end
