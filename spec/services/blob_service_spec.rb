# spec/services/blob_service_spec.rb
require 'rails_helper'

RSpec.describe BlobService, type: :service do
  let(:backend)      { instance_double(StorageBackends::Base) }
  let(:resolver)     { double('resolver') }
  let(:backend_name) { 'local' }
  let(:service) do
    described_class.new(
      backend:      backend,
      backend_name: backend_name,
      resolver:     resolver
    )
  end

  let(:id)          { UuidV7.generate }
  let(:binary_data) { "hello\x00binary".b }

  describe '#store' do
    before { allow(backend).to receive(:upload) }

    it 'calls backend.upload with id and binary_data' do
      service.store(id: id, binary_data: binary_data)
      expect(backend).to have_received(:upload).with(id, binary_data)
    end

    it 'creates a BlobMetadata record with correct attributes' do
      expect { service.store(id: id, binary_data: binary_data) }
        .to change(BlobMetadata, :count).by(1)

      meta = BlobMetadata.find(id)
      expect(meta.size).to eq(binary_data.bytesize)
      expect(meta.storage_backend).to eq(backend_name)
      expect(meta.id).to eq(id)
    end

    it 'uses the provided id as the BlobMetadata primary key' do
      service.store(id: id, binary_data: binary_data)
      expect(BlobMetadata.exists?(id)).to be true
    end

    it 'rolls back BlobMetadata when backend.upload raises' do
      allow(backend).to receive(:upload).and_raise(RuntimeError, 'network error')

      expect { service.store(id: id, binary_data: binary_data) }
        .to raise_error(RuntimeError, 'network error')
      expect(BlobMetadata.exists?(id)).to be false
    end

    it 'rolls back backend upload when BlobMetadata.create! raises' do
      allow(backend).to receive(:upload)
      bad_service = described_class.new(
        backend:      backend,
        backend_name: 'invalid-backend',
        resolver:     resolver
      )

      expect { bad_service.store(id: id, binary_data: binary_data) }
        .to raise_error(ActiveRecord::RecordInvalid)
      expect(BlobMetadata.exists?(id)).to be false
    end
  end

  describe '#retrieve' do
    let(:download_backend) { instance_double(StorageBackends::Base) }

    before do
      allow(backend).to receive(:upload)
      service.store(id: id, binary_data: binary_data)
      allow(resolver).to receive(:call).with(backend_name).and_return(download_backend)
      allow(download_backend).to receive(:download).with(id).and_return(binary_data)
    end

    it 'resolves the download backend using metadata.storage_backend' do
      service.retrieve(id: id)
      expect(resolver).to have_received(:call).with(backend_name)
    end

    it 'calls download on the resolved backend' do
      service.retrieve(id: id)
      expect(download_backend).to have_received(:download).with(id)
    end

    it 'returns data, size, and created_at' do
      result = service.retrieve(id: id)
      expect(result[:data]).to eq(binary_data)
      expect(result[:size]).to eq(binary_data.bytesize)
      expect(result[:created_at]).not_to be_nil
    end

    it 'raises ActiveRecord::RecordNotFound for unknown id' do
      expect { service.retrieve(id: 'does-not-exist') }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
