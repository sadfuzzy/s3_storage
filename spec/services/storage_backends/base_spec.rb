require 'rails_helper'

RSpec.describe StorageBackends::Base do
  subject(:backend) { described_class.new }

  describe '#upload' do
    it 'raises NotImplementedError with class name' do
      expect { backend.upload('test-id', 'binary'.b) }
        .to raise_error(NotImplementedError, /StorageBackends::Base#upload/)
    end
  end

  describe '#download' do
    it 'raises NotImplementedError with class name' do
      expect { backend.download('test-id') }
        .to raise_error(NotImplementedError, /StorageBackends::Base#download/)
    end
  end
end
