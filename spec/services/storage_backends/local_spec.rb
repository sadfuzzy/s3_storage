require 'rails_helper'
require 'tmpdir'

RSpec.describe StorageBackends::Local do
  let(:tmpdir)  { Dir.mktmpdir('moyasar_local_spec') }
  let(:backend) { described_class.new(base_path: tmpdir) }
  let(:id)      { '019eb884-4e72-7043-92ac-9953071bce69' }
  let(:binary)  { "hello\x00\xFF world".b }

  after { FileUtils.remove_entry(tmpdir) }

  describe '#upload' do
    it 'writes binary data to a sharded file path' do
      backend.upload(id, binary)
      sharded_path = File.join(tmpdir, '01', '9e', "#{id}.bin")
      expect(File.exist?(sharded_path)).to be true
      expect(File.binread(sharded_path)).to eq(binary)
    end

    it 'creates parent directories automatically' do
      backend.upload(id, binary)
      expect(File.directory?(File.join(tmpdir, '01', '9e'))).to be true
    end

    it 'overwrites an existing file on re-upload' do
      backend.upload(id, binary)
      new_data = 'updated'.b
      backend.upload(id, new_data)
      sharded_path = File.join(tmpdir, '01', '9e', "#{id}.bin")
      expect(File.binread(sharded_path)).to eq(new_data)
    end
  end

  describe '#download' do
    it 'returns the exact binary data that was uploaded' do
      backend.upload(id, binary)
      expect(backend.download(id)).to eq(binary)
    end

    it 'raises an error when the file does not exist' do
      missing = '00000000-0000-0000-0000-000000000001'
      expect { backend.download(missing) }
        .to raise_error(RuntimeError, /not found/)
    end
  end

  describe 'path traversal protection' do
    it 'rejects ids with path separators' do
      expect { backend.upload('../../../etc/passwd-0000-0000-0000-000000000000', 'x'.b) }
        .to raise_error(ArgumentError, /invalid blob id/)
    end

    it 'rejects ids that are not UUID format' do
      expect { backend.upload('not-a-uuid', 'x'.b) }
        .to raise_error(ArgumentError, /invalid blob id/)
    end

    it 'rejects nil id' do
      expect { backend.upload(nil, 'x'.b) }
        .to raise_error(ArgumentError, /invalid blob id/)
    end
  end

  describe 'directory sharding' do
    it 'shards using first 2 hex chars and next 2 hex chars of stripped UUID' do
      id2 = 'abcdef12-3456-7890-abcd-ef1234567890'
      backend.upload(id2, 'x'.b)
      expect(File.exist?(File.join(tmpdir, 'ab', 'cd', "#{id2}.bin"))).to be true
    end
  end
end
