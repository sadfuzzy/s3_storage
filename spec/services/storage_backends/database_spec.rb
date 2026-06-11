require 'rails_helper'

RSpec.describe StorageBackends::Database do
  let(:backend) { described_class.new }
  let(:id)      { UuidV7.generate }
  let(:binary)  { "binary\x00data\xFF".b }

  # database_storage_blobs.blob_id is FK to blob_metadata.id — create metadata first
  let!(:metadata) { create(:blob_metadata, id: id, storage_backend: 'database') }

  describe '#upload' do
    it 'creates a DatabaseStorageBlob with the binary data' do
      expect { backend.upload(id, binary) }
        .to change(DatabaseStorageBlob.unscoped, :count).by(1)
    end

    it 'stores the correct binary payload' do
      backend.upload(id, binary)
      stored = DatabaseStorageBlob.where(blob_id: id).pick(:binary_data)
      expect(stored).to eq(binary)
    end

    it 'associates the blob with the correct blob_id' do
      backend.upload(id, binary)
      blob = DatabaseStorageBlob.find_by(blob_id: id)
      expect(blob).not_to be_nil
    end
  end

  describe '#download' do
    before { backend.upload(id, binary) }

    it 'returns the exact binary data' do
      expect(backend.download(id)).to eq(binary)
    end

    it 'returns binary encoding' do
      expect(backend.download(id).encoding).to eq(Encoding::BINARY)
    end

    it 'raises ActiveRecord::RecordNotFound for unknown id' do
      expect { backend.download('no-such-id') }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
