class BlobMetadata < ApplicationRecord
  self.table_name = 'blob_metadata'

  VALID_BACKENDS = %w[local database ftp s3].freeze

  validates :storage_backend, presence: true, inclusion: { in: VALID_BACKENDS }
  validates :size, presence: true, numericality: { greater_than_or_equal_to: 0 }
end
