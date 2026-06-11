require 'rails_helper'

RSpec.describe DatabaseStorageBlob, type: :model do
  let(:metadata) { create(:blob_metadata, storage_backend: 'database') }
  let(:binary)   { "hello\x00\xFF binary".b }

  describe 'columns' do
    it { is_expected.to have_db_column(:id).of_type(:string) }
    it { is_expected.to have_db_column(:blob_id).of_type(:string) }
    it { is_expected.to have_db_column(:binary_data).of_type(:binary) }
  end

  describe 'associations' do
    it { is_expected.to belong_to(:blob_metadata).with_foreign_key(:blob_id) }
  end

  describe 'binary data isolation' do
    it 'excludes binary_data from default SELECT queries' do
      DatabaseStorageBlob.create!(blob_id: metadata.id, binary_data: binary)

      record = DatabaseStorageBlob.find_by(blob_id: metadata.id)
      expect(record.attributes).not_to have_key('binary_data')
    end

    it 'returns binary_data when explicitly selected via pick' do
      DatabaseStorageBlob.create!(blob_id: metadata.id, binary_data: binary)

      raw = DatabaseStorageBlob.where(blob_id: metadata.id).pick(:binary_data)
      expect(raw).to eq(binary)
    end
  end
end
