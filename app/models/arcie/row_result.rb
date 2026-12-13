module Arcie
  # The outcome of one CSV row in the last test import or import of an {Arcie::Import}:
  # the primary key of the imported record, whether it was inserted or an existing one
  # updated, and the validation messages when it failed.
  class RowResult < ResultsRecord
    self.table_name = "arcie_row_results"
    # MariaDB's json is text, which Rails reads as such
    attribute :messages, :json

    scope :failed, -> { where.not(messages: nil) }

    # @return [Hash] The row's outcome, like {Arcie::Importer#result} values: +"id"+, and +"errors"+ when it failed
    def to_result
      messages ? {"id" => record_id, "errors" => messages} : {"id" => record_id}
    end
  end
end
