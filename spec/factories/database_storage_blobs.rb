FactoryBot.define do
  factory :database_storage_blob do
    blob_id     { create(:blob_metadata, storage_backend: 'database').id }
    binary_data { "test binary".b }
  end
end
