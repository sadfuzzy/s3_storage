class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class
  include UuidV7PrimaryKey
end
