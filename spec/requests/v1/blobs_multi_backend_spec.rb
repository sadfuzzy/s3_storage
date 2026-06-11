require 'rails_helper'
require 'tmpdir'

RSpec.describe 'V1 Blobs API — multi-backend integration', type: :request do
  let(:auth_headers) { { 'Authorization' => 'Bearer test-api-token' } }
  let(:json_headers) { auth_headers.merge('Content-Type' => 'application/json') }
  let(:id)           { UuidV7.generate }
  let(:binary)       { "multi\x00backend\xFF test".b }
  let(:encoded)      { Base64.strict_encode64(binary) }

  # -----------------------------------------------------------------------
  # LOCAL backend
  # -----------------------------------------------------------------------
  describe 'local backend' do
    let(:tmpdir) { Dir.mktmpdir('phase6_local') }

    before do
      ENV['STORAGE_BACKEND']    = 'local'   # overrides rails_helper's 'database'
      ENV['LOCAL_STORAGE_PATH'] = tmpdir
    end

    after do
      ENV.delete('LOCAL_STORAGE_PATH')
      FileUtils.remove_entry(tmpdir)
      # rails_helper after hook restores STORAGE_BACKEND
    end

    it 'POST stores the blob and GET retrieves identical binary data' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      expect(response).to have_http_status(:created)

      get "/v1/blobs/#{id}", headers: auth_headers
      expect(response).to have_http_status(:ok)

      body = JSON.parse(response.body)
      expect(body['id']).to eq(id)
      expect(Base64.strict_decode64(body['data'])).to eq(binary)
      expect(body['size']).to eq(binary.bytesize)
    end

    it 'writes a sharded file under the storage path' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      hex           = id.tr('-', '')
      expected_path = File.join(tmpdir, hex[0..1], hex[2..3], "#{id}.bin")
      expect(File.exist?(expected_path)).to be true
    end
  end

  # -----------------------------------------------------------------------
  # FTP backend — in-memory mock FTP "server"
  # -----------------------------------------------------------------------
  describe 'ftp backend' do
    let(:ftp_store) { {} }
    let(:ftp_spy)   { instance_double(Net::FTP) }

    before do
      ENV['STORAGE_BACKEND'] = 'ftp'   # overrides rails_helper's 'database'
      ENV['FTP_HOST']        = 'ftp.test.local'
      ENV['FTP_USER']        = 'ftpuser'
      ENV['FTP_PASSWORD']    = 'ftppass'
      ENV['FTP_PATH']        = '/uploads'
      ENV['FTP_PORT']        = '21'

      allow(Net::FTP).to receive(:open).and_yield(ftp_spy)
      allow(ftp_spy).to receive(:passive=)
      allow(ftp_spy).to receive(:login)
      allow(ftp_spy).to receive(:chdir)

      # Capture upload bytes into ftp_store hash keyed by filename
      allow(ftp_spy).to receive(:storbinary) do |cmd, io, _blocksize|
        filename = cmd.split(' ').last   # "STOR uuid.bin" -> "uuid.bin"
        ftp_store[filename] = io.read
      end

      # Serve download bytes from ftp_store hash
      allow(ftp_spy).to receive(:retrbinary) do |cmd, _blocksize, &block|
        filename = cmd.split(' ').last   # "RETR uuid.bin" -> "uuid.bin"
        block.call(ftp_store[filename] || '')
      end
    end

    after do
      %w[FTP_HOST FTP_USER FTP_PASSWORD FTP_PATH FTP_PORT].each { |k| ENV.delete(k) }
      # rails_helper after hook restores STORAGE_BACKEND
    end

    it 'POST stores the blob and GET retrieves identical binary data' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      expect(response).to have_http_status(:created)

      get "/v1/blobs/#{id}", headers: auth_headers
      expect(response).to have_http_status(:ok)

      body = JSON.parse(response.body)
      expect(body['id']).to eq(id)
      expect(Base64.strict_decode64(body['data'])).to eq(binary)
      expect(body['size']).to eq(binary.bytesize)
    end

    it 'sends STOR and RETR commands with the blob id as filename' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      expect(ftp_spy).to have_received(:storbinary) do |cmd, _io, _bs|
        expect(cmd).to eq("STOR #{id}.bin")
      end

      get "/v1/blobs/#{id}", headers: auth_headers
      expect(ftp_spy).to have_received(:retrbinary) do |cmd, _bs|
        expect(cmd).to eq("RETR #{id}.bin")
      end
    end
  end

  # -----------------------------------------------------------------------
  # S3 backend — WebMock in-memory store
  # -----------------------------------------------------------------------
  describe 's3 backend' do
    let(:s3_store)    { {} }
    let(:s3_bucket)   { 'test-bucket' }
    let(:s3_endpoint) { 'https://s3.us-east-1.amazonaws.com' }

    before do
      ENV['STORAGE_BACKEND']      = 's3'   # overrides rails_helper's 'database'
      ENV['S3_BUCKET']            = s3_bucket
      ENV['S3_REGION']            = 'us-east-1'
      ENV['S3_ENDPOINT']          = s3_endpoint
      ENV['S3_ACCESS_KEY_ID']     = 'AKIATEST'
      ENV['S3_SECRET_ACCESS_KEY'] = 'testsecret'

      # Capture PUT body into s3_store keyed by path
      stub_request(:put, /s3\.us-east-1\.amazonaws\.com/)
        .to_return do |req|
          s3_store[req.uri.path] = req.body
          { status: 200, body: '' }
        end

      # Serve GET body from s3_store
      stub_request(:get, /s3\.us-east-1\.amazonaws\.com/)
        .to_return do |req|
          { status: 200, body: s3_store[req.uri.path].to_s }
        end
    end

    after do
      %w[S3_BUCKET S3_REGION S3_ENDPOINT S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY].each { |k| ENV.delete(k) }
      # rails_helper after hook restores STORAGE_BACKEND
    end

    it 'POST stores the blob and GET retrieves identical binary data' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      expect(response).to have_http_status(:created)

      get "/v1/blobs/#{id}", headers: auth_headers
      expect(response).to have_http_status(:ok)

      body = JSON.parse(response.body)
      expect(body['id']).to eq(id)
      expect(Base64.strict_decode64(body['data'])).to eq(binary)
      expect(body['size']).to eq(binary.bytesize)
    end

    it 'signs both PUT and GET requests with AWS4-HMAC-SHA256' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
      expect(WebMock).to have_requested(:put, "#{s3_endpoint}/#{s3_bucket}/#{id}")
        .with(headers: { 'Authorization' => /^AWS4-HMAC-SHA256 / })

      get "/v1/blobs/#{id}", headers: auth_headers
      expect(WebMock).to have_requested(:get, "#{s3_endpoint}/#{s3_bucket}/#{id}")
        .with(headers: { 'Authorization' => /^AWS4-HMAC-SHA256 / })
    end
  end
end
