require 'rails_helper'

RSpec.describe StorageBackends::Ftp do
  let(:backend) do
    described_class.new(
      host:     'ftp.example.com',
      port:     21,
      username: 'ftpuser',
      password: 'ftppass',
      path:     '/uploads'
    )
  end

  let(:id)      { UuidV7.generate }
  let(:binary)  { "ftp\x00binary".b }
  let(:ftp_spy) { instance_double(Net::FTP) }

  before do
    allow(Net::FTP).to receive(:open).with('ftp.example.com', port: 21).and_yield(ftp_spy)
    allow(ftp_spy).to receive(:passive=)
    allow(ftp_spy).to receive(:login).with('ftpuser', 'ftppass')
    allow(ftp_spy).to receive(:chdir).with('/uploads')
  end

  describe '#upload' do
    before { allow(ftp_spy).to receive(:storbinary) }

    it 'opens an FTP connection to the configured host and port' do
      backend.upload(id, binary)
      expect(Net::FTP).to have_received(:open).with('ftp.example.com', port: 21)
    end

    it 'logs in with the configured credentials' do
      backend.upload(id, binary)
      expect(ftp_spy).to have_received(:login).with('ftpuser', 'ftppass')
    end

    it 'enables passive mode' do
      backend.upload(id, binary)
      expect(ftp_spy).to have_received(:passive=).with(true)
    end

    it 'changes to the configured remote path' do
      backend.upload(id, binary)
      expect(ftp_spy).to have_received(:chdir).with('/uploads')
    end

    it 'stores the binary file using STOR command' do
      backend.upload(id, binary)
      expect(ftp_spy).to have_received(:storbinary) do |cmd, io, _blocksize|
        expect(cmd).to eq("STOR #{id}.bin")
        expect(io.read).to eq(binary)
      end
    end
  end

  describe '#download' do
    it 'retrieves binary data using RETR command' do
      chunks = [binary[0..2], binary[3..]]
      allow(ftp_spy).to receive(:retrbinary) do |cmd, _blocksize, &block|
        expect(cmd).to eq("RETR #{id}.bin")
        chunks.each { |c| block.call(c) }
      end

      result = backend.download(id)
      expect(result).to eq(binary)
    end

    it 'returns binary-encoded data' do
      allow(ftp_spy).to receive(:retrbinary) do |_cmd, _bs, &block|
        block.call(binary)
      end
      expect(backend.download(id).encoding).to eq(Encoding::BINARY)
    end
  end
end
