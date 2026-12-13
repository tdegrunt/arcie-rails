class User < ApplicationRecord
  def to_s
    [first_name, last_name].compact_blank.join(" ")
  end
end
