require 'rails_helper'

RSpec.describe StorageBackends::Resolver do
  # Stub concrete backends so resolver can instantiate them before Phase 4 exists.
  before do
    stub_const('StorageBackends::Local',    Class.new(StorageBackends::Base))
    stub_const('StorageBackends::Database', Class.new(StorageBackends::Base))
    stub_const('StorageBackends::Ftp',      Class.new(StorageBackends::Base))
    stub_const('StorageBackends::S3',       Class.new(StorageBackends::Base))
  end

  describe '.call' do
    %w[local database ftp s3].each do |key|
      it "resolves '#{key}' to a StorageBackends::Base instance" do
        expect(described_class.call(key)).to be_a(StorageBackends::Base)
      end
    end

    it 'raises ArgumentError for an unknown key' do
      expect { described_class.call('glacier') }
        .to raise_error(ArgumentError, /Unknown storage backend: "glacier"/)
    end

    it 'falls back to STORAGE_BACKEND env var when called with no argument' do
      allow(ENV).to receive(:fetch).with('STORAGE_BACKEND', 'local').and_return('local')
      expect(described_class.call).to be_a(StorageBackends::Base)
    end

    it 'resolves uppercase keys case-insensitively' do
      expect(described_class.call('LOCAL')).to be_a(StorageBackends::Base)
    end

    it 'raises ArgumentError for nil input' do
      expect { described_class.call(nil) }
        .to raise_error(ArgumentError, /Unknown storage backend/)
    end
  end
end
