module UuidV7PrimaryKey
  extend ActiveSupport::Concern

  included do
    before_create :assign_uuid_v7_id
  end

  private

  def assign_uuid_v7_id
    self.id ||= UuidV7.generate
  end
end
