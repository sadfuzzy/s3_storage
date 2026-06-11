class DatabaseStorageBlob < ApplicationRecord
  belongs_to :blob_metadata, foreign_key: :blob_id, primary_key: :id

  # Prevent multi-MB payloads from loading on incidental queries.
  # Use .unscoped or .pick(:binary_data) to read raw bytes.
  default_scope { select(column_names - ['binary_data']) }
end
