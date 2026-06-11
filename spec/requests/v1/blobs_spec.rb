require 'rails_helper'

RSpec.describe 'V1 Blobs API', type: :request do
  let(:auth_headers) { { 'Authorization' => 'Bearer test-api-token' } }
  let(:json_headers) { auth_headers.merge('Content-Type' => 'application/json') }
  let(:id)           { UuidV7.generate }
  let(:binary)       { "test\x00binary".b }
  let(:encoded)      { Base64.strict_encode64(binary) }

  describe 'POST /v1/blobs' do
    context 'with valid authorization and payload' do
      it 'returns 201 and the blob id' do
        post '/v1/blobs', params: { id: id, data: encoded }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:created)
        expect(JSON.parse(response.body)['id']).to eq(id)
      end

      it 'persists BlobMetadata in the database' do
        post '/v1/blobs', params: { id: id, data: encoded }.to_json,
             headers: json_headers
        expect(BlobMetadata.exists?(id)).to be true
      end

      it 'stores the binary payload via the database backend' do
        post '/v1/blobs', params: { id: id, data: encoded }.to_json,
             headers: json_headers
        stored = DatabaseStorageBlob.where(blob_id: id).pick(:binary_data)
        expect(stored).to eq(binary)
      end
    end

    context 'with invalid Base64' do
      it 'returns 400' do
        post '/v1/blobs', params: { id: id, data: 'not!!!valid===base64' }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:bad_request)
        expect(JSON.parse(response.body)['error']).to match(/base64/i)
      end
    end

    context 'with invalid id format' do
      it 'returns 400 for non-UUID id' do
        post '/v1/blobs', params: { id: 'not-a-uuid', data: encoded }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:bad_request)
        expect(JSON.parse(response.body)['error']).to match(/invalid id/i)
      end

      it 'returns 400 for path-traversal attempt in id' do
        post '/v1/blobs', params: { id: '../../../etc/passwd', data: encoded }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:bad_request)
      end
    end

    context 'with missing params' do
      it 'returns 400 when id is missing' do
        post '/v1/blobs', params: { data: encoded }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:bad_request)
      end

      it 'returns 400 when data is missing' do
        post '/v1/blobs', params: { id: id }.to_json,
             headers: json_headers
        expect(response).to have_http_status(:bad_request)
      end
    end
  end

  describe 'GET /v1/blobs/:id' do
    before do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: json_headers
    end

    context 'with valid authorization' do
      it 'returns 200 with id, Base64 data, size, and created_at' do
        get "/v1/blobs/#{id}", headers: auth_headers
        expect(response).to have_http_status(:ok)
        body = JSON.parse(response.body)
        expect(body['id']).to eq(id)
        expect(Base64.strict_decode64(body['data'])).to eq(binary)
        expect(body['size']).to eq(binary.bytesize)
        expect(body['created_at']).to match(/\d{4}-\d{2}-\d{2}T/)
      end

      it 'returns 404 for an unknown id' do
        get "/v1/blobs/#{UuidV7.generate}", headers: auth_headers
        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)['error']).to match(/not found/i)
      end
    end

    context 'without authorization' do
      it 'returns 401' do
        get "/v1/blobs/#{id}"
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe 'authentication' do
    it 'returns 401 when Authorization header is missing' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 401 when token is wrong' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Authorization' => 'Bearer wrong-token', 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end

    it 'returns 401 for a non-Bearer scheme' do
      post '/v1/blobs', params: { id: id, data: encoded }.to_json,
           headers: { 'Authorization' => 'Basic dXNlcjpwYXNz', 'Content-Type' => 'application/json' }
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
