FactoryBot.define do
  factory :blob_metadata do
    size            { 1024 }
    storage_backend { 'local' }
  end
end
