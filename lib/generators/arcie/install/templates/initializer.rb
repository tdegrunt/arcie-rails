# The Arcie controllers inherit from this controller, so its authentication and
# authorization callbacks protect the imports UI. Pick a controller that only
# lets administrators in.
Arcie::Rails.parent_controller = "ApplicationController"

# Number of imports shown on the recent imports page.
# Arcie::Rails.recent_imports_limit = 50

# Mark models as importable, and choose which columns can be imported:
#
#   class Product < ApplicationRecord
#     arcie_importable deny: [:id, /_at\z/], unique_by: [[:number]]
#   end

# Imports belong to what this returns, as the current account, and only its imports
# are shown. Leave it out when every administrator may see every import.
# Arcie::Rails.current_owner = -> { Current.account }

# The job class imports run in inherits from this one, as to carry Current attributes into it.
# Arcie::Rails.parent_job = "ApplicationJob"
