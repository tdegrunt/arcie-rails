Arcie::Rails.parent_controller = "ApplicationController"

# Mensa's icons are Font Awesome classes
Arcie::Rails.mensa_head = -> do
  stylesheet_link_tag("tailwind") +
    stylesheet_link_tag("https://cdnjs.cloudflare.com/ajax/libs/font-awesome/6.7.2/css/all.min.css") +
    javascript_importmap_tags("mensa")
end

# The editor takes larger files in the demo, to try it with them: ARCIE_EDITABLE_ROWS=500000
Arcie::Rails.editable_rows = Integer(ENV["ARCIE_EDITABLE_ROWS"]) if ENV["ARCIE_EDITABLE_ROWS"]
