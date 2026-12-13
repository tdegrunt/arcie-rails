module Orders
  class SalesOrder < ::Order
    arcie_importable deny: [:id, /_at\z/, "account_*"], allow: [:account_id], label: "Sales orders"
  end
end
