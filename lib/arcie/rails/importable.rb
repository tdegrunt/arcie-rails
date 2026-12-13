require "active_support/concern"

module Arcie
  module Rails
    # Adds +arcie_importable+ to Active Record models.
    #
    # @example Deny the primary key, timestamps and nested account columns, but allow the account_id foreign key
    #   class Order < ApplicationRecord
    #     arcie_importable deny: [:id, /_at\z/, "account_*"], allow: [:account_id]
    #   end
    #
    # @example Another system's headers and values, and scheduling what was inserted afterwards
    #   class Member < ApplicationRecord
    #     arcie_importable allow: [:code, :name, :gender],
    #       columns: {code: {header: "Code"}, gender: {header: "Sex", convert: ->(value) { {"M" => "male", "F" => "female"}[value] }}},
    #       after_import: ->(inserted:, updated:) { WelcomeMailJob.perform_later(inserted) }
    #   end
    #
    # @example Two importers: the default one for our own format, one for the CRM's export
    #   class Contact < ApplicationRecord
    #     arcie_importable allow: [:code, :first_name, :last_name], unique_by: [[:code]]
    #     arcie_importable :crm, allow: [:code, :first_name, :last_name], unique_by: [[:code]],
    #       columns: {code: {header: "Code"}, first_name: {header: "Given name"}, last_name: {header: "Family name"}}
    #   end
    #
    # @example Allow only a fixed set of columns, matched by unique number
    #   class Product < ApplicationRecord
    #     arcie_importable allow: [:number, :name, "price_*"], unique_by: [[:number]], label: "Catalog"
    #   end
    module Importable
      extend ActiveSupport::Concern

      IMPORTER_OPTIONS = %i[deny allow unique_by nested_unique_by extra_attributes_store columns].freeze

      class_methods do
        # Makes the model available in the Arcie UI. Declared again with a name, it gets another
        # importer, as for another system's export of the same records.
        #
        # @param name [Symbol, nil] The importer's name, nil for the model's default importer.
        #   Declaring a name again replaces its importer.
        # @param deny [Array<Symbol, String, Regexp>, nil] Denied column patterns, see {Arcie::Importer#initialize}
        # @param allow [Array<Symbol, String, Regexp>, nil] Allowed column patterns, applied after +deny+
        # @param scope [Proc, nil] Relation to import into and export from, evaluated on the model
        #   (+-> { where(archived: false) }+). Defaults to +all+.
        # @param target_scope [Proc, nil] Relation of the records an import goes into, its targets
        #   (+-> { Account.all }+), as a list's subscribers into that list. With it the importer
        #   is built with a target, see {Definition#importer}, and +scope+ may take it as a parameter.
        # @param label [String, Proc, nil] Name shown in the UI, a Proc called each time (+-> { I18n.t(...) }+).
        #   Defaults to the pluralized human model name,
        #   and a named importer's name in parentheses after it.
        # @param after_import [Proc, nil] Called once an import is done (not a test import), with the ids of the
        #   records it inserted and of those it updated (+inserted:+, +updated:+), for what should follow an import,
        #   as the rows are upserted without the model's other callbacks
        # @param options [Hash] Other {Arcie::Importer} options: +unique_by+, +nested_unique_by+, +extra_attributes_store+,
        #   +columns+ (headers, converters and lookups per column)
        # @return [void]
        def arcie_importable(name = nil, deny: nil, allow: nil, scope: nil, target_scope: nil, label: nil, after_import: nil, **options)
          unknown = options.keys - IMPORTER_OPTIONS
          raise ArgumentError, "Unknown arcie_importable options: #{unknown.join(", ")}" if unknown.any?

          definition = Definition.new(self, name: name, options: options.merge(deny: deny, allow: allow).compact,
            scope: scope, target_scope: target_scope, label: label, after_import: after_import)
          self.arcie_definitions = arcie_definitions.merge(definition.name => definition)
          Arcie::Rails.register(definition)
        end

        # @param name [Symbol, nil] The importer's name, nil for the default one
        # @return [Definition]
        # @raise [KeyError] when the model has no importer by that name
        def arcie_importable_definition(name = nil)
          arcie_definitions.fetch(name&.to_sym) { raise KeyError, "#{self.name} has no #{name ? "#{name} " : "default "}arcie importer" }
        end

        # Builds the importer with that name, as declared.
        #
        # @param name [Symbol, nil] The importer's name, nil for the default one
        # @param target [ActiveRecord::Base, nil] The record imported into, required by an importer with a +target_scope+
        # @return [Arcie::Importer]
        def arcie_importer(name = nil, target: nil)
          arcie_importable_definition(name).importer(target: target)
        end
      end

      included do
        # Definitions by name, a subclass's own merged into its parent's
        class_attribute :arcie_definitions, instance_accessor: false, default: {}
      end
    end
  end
end
