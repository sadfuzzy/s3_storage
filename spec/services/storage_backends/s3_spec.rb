require 'rails_helper'

RSpec.describe StorageBackends::S3 do
  let(:bucket)   { 'test-bucket' }
  let(:region)   { 'us-east-1' }
  let(:endpoint) { 'https://s3.us-east-1.amazonaws.com' }
  let(:backend) do
    described_class.new(
      bucket:            bucket,
      region:            region,
      endpoint:          endpoint,
      access_key_id:     'AKIATEST',
      secret_access_key: 'testsecret'
    )
  end

  let(:id)     { UuidV7.generate }
  let(:binary) { "s3\x00data".b }

  describe '#upload' do
    before do
      stub_request(:put, "#{endpoint}/#{bucket}/#{id}")
        .to_return(status: 200, body: '')
    end

    it 'makes a PUT request to the correct S3 URL' do
      backend.upload(id, binary)
      expect(WebMock).to have_requested(:put, "#{endpoint}/#{bucket}/#{id}")
    end

    it 'sends the binary data as the request body' do
      backend.upload(id, binary)
      expect(WebMock).to have_requested(:put, "#{endpoint}/#{bucket}/#{id}")
        .with(body: binary)
    end

    it 'includes an Authorization header starting with AWS4-HMAC-SHA256' do
      backend.upload(id, binary)
      expect(WebMock).to have_requested(:put, "#{endpoint}/#{bucket}/#{id}")
        .with(headers: { 'Authorization' => /^AWS4-HMAC-SHA256 / })
    end

    it 'includes x-amz-date header in YYYYMMDDTHHMMSSZ format' do
      backend.upload(id, binary)
      expect(WebMock).to have_requested(:put, "#{endpoint}/#{bucket}/#{id}")
        .with(headers: { 'x-amz-date' => /^\d{8}T\d{6}Z$/ })
    end

    it 'includes x-amz-content-sha256 header' do
      backend.upload(id, binary)
      expect(WebMock).to have_requested(:put, "#{endpoint}/#{bucket}/#{id}")
        .with(headers: { 'x-amz-content-sha256' => /^[0-9a-f]{64}$/ })
    end

    it 'raises on non-2xx response' do
      stub_request(:put, "#{endpoint}/#{bucket}/#{id}")
        .to_return(status: 403, body: '<Error><Code>AccessDenied</Code></Error>')
      expect { backend.upload(id, binary) }
        .to raise_error(RuntimeError, /S3 upload failed: 403/)
    end
  end

  describe '#download' do
    before do
      stub_request(:get, "#{endpoint}/#{bucket}/#{id}")
        .to_return(status: 200, body: binary,
                   headers: { 'Content-Type' => 'application/octet-stream' })
    end

    it 'makes a GET request to the correct S3 URL' do
      backend.download(id)
      expect(WebMock).to have_requested(:get, "#{endpoint}/#{bucket}/#{id}")
    end

    it 'returns binary-encoded response body' do
      result = backend.download(id)
      expect(result).to eq(binary)
      expect(result.encoding).to eq(Encoding::BINARY)
    end

    it 'includes an Authorization header' do
      backend.download(id)
      expect(WebMock).to have_requested(:get, "#{endpoint}/#{bucket}/#{id}")
        .with(headers: { 'Authorization' => /^AWS4-HMAC-SHA256 / })
    end

    it 'raises on non-2xx response' do
      stub_request(:get, "#{endpoint}/#{bucket}/#{id}")
        .to_return(status: 404, body: '<Error><Code>NoSuchKey</Code></Error>')
      expect { backend.download(id) }
        .to raise_error(RuntimeError, /S3 download failed: 404/)
    end
  end

  describe 'id validation' do
    it 'rejects non-UUID ids in upload' do
      expect { backend.upload('../../secret', 'x'.b) }
        .to raise_error(ArgumentError, /invalid blob id/)
    end

    it 'rejects non-UUID ids in download' do
      expect { backend.download('not-a-uuid') }
        .to raise_error(ArgumentError, /invalid blob id/)
    end
  end
end
